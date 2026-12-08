import SwiftUI
import Synchronization

/// Single-meeting Q&A view with live token streaming, inline clickable `[12:34]`
/// citations, Fast/Full context mode, elapsed timer, copy, and regenerate.
struct MeetingAskView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    @AppStorage("askFastMode") private var fastMode = true
    let meeting: Meeting
    let segments: [TranscriptSegment]
    let onJumpToSeconds: (Double) -> Void

    @State private var exchanges: [AskExchange] = []
    @State private var draft = ""
    @State private var activeTask: Task<Void, Never>?
    @State private var activeStartDate: Date?
    @FocusState private var inputFocused: Bool

    private var hasContext: Bool {
        !segments.isEmpty
            || !meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var isRunning: Bool { activeTask != nil }

    private var maxDuration: Double? {
        segments.map(\.endSeconds).filter(\.isFinite).max()
    }

    private var scopeSummary: String {
        let provider = askProviderShortName()
        if let dur = maxDuration, dur >= 60 {
            return "\(provider) · \(Int((dur / 60).rounded()))m transcript"
        }
        return provider
    }

    var body: some View {
        VStack(spacing: 0) {
            if !hasContext {
                EmptyStateView(
                    icon: "text.bubble",
                    title: "Nothing to ask yet",
                    message: "Record or write notes in this meeting first, then ask questions here.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if exchanges.isEmpty {
                                AskEmptyStarter(
                                    title: "Ask about this meeting",
                                    subtitle: "Streams locally via \(askProviderShortName()) with clickable transcript timestamps.",
                                    starters: MeetingAskService.starterQuestions,
                                    disabled: isRunning,
                                    onPick: ask)
                            } else {
                                ForEach(exchanges) { exchange in
                                    AskExchangeRow(
                                        exchange: exchange,
                                        thinkingLabel: "Thinking with \(askProviderShortName())…",
                                        startDate: exchange.isStreaming ? activeStartDate : nil,
                                        renderedMarkdown: CitationParser.linkifyTimestamps(
                                            in: exchange.answer, maxDuration: maxDuration),
                                        openAISettings: openAISettings,
                                        onOpenCitationURL: handleCitationURL,
                                        onTapCitation: { onJumpToSeconds($0.seconds) },
                                        onRegenerate: isRunning ? nil : { ask(exchange.question) }
                                    )
                                    .id(exchange.id)
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 22)
                        .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .onChange(of: exchanges.last?.answer.count) {
                        if let last = exchanges.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                    .onChange(of: exchanges.count) {
                        if let last = exchanges.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }

                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
                AskComposerBar(
                    placeholder: "Ask about this meeting…",
                    draft: $draft,
                    fastMode: $fastMode,
                    isRunning: isRunning,
                    metaLabel: scopeSummary,
                    showClear: !exchanges.isEmpty && !isRunning,
                    focus: $inputFocused,
                    onClear: { exchanges.removeAll() },
                    onStop: cancelActive,
                    onSubmit: submitDraft
                )
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .frame(maxWidth: Theme.maxReadingColumnWidth + 56)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .background(Theme.canvasBg)
        .onAppear { inputFocused = true }
        .onDisappear { cancelActive(markCancelled: false) }
    }

    private func handleCitationURL(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == CitationParser.urlScheme,
            url.host == "t",
            let secs = Double(url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        else { return .systemAction }
        onJumpToSeconds(secs)
        return .handled
    }

    private func submitDraft() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isRunning else { return }
        draft = ""
        ask(q)
    }

    private func cancelActive() { cancelActive(markCancelled: true) }

    private func cancelActive(markCancelled: Bool) {
        activeTask?.cancel()
        activeTask = nil
        activeStartDate = nil
        if markCancelled, let idx = exchanges.indices.last, exchanges[idx].isStreaming {
            exchanges[idx].isStreaming = false
            if exchanges[idx].answer.isEmpty {
                exchanges[idx].error = "Cancelled."
            }
        }
    }

    private func ask(_ question: String) {
        let id = UUID().uuidString
        let prior = exchanges
        let useFast = fastMode
        let startedAt = Date.now
        activeStartDate = startedAt
        exchanges.append(
            AskExchange(
                id: id, question: question, answer: "", citations: [], isStreaming: true, error: nil))

        let meeting = self.meeting
        let finalSegments = self.segments.filter(\.isFinal)
        let sourceSegments = finalSegments.isEmpty ? self.segments : finalSegments
        let providerID = LLMProviders.currentID
        let vocabulary = Glossary.current()
        let duration = maxDuration
        let buffer = StreamChunkBuffer()

        activeTask = Task {
            let prompt = await TaskSupport.runDetached(priority: .userInitiated) {
                MeetingAskService.buildMeetingPrompt(
                    meeting: meeting,
                    segments: sourceSegments,
                    question: question,
                    history: prior,
                    vocabulary: vocabulary,
                    fast: useFast)
            }
            guard !Task.isCancelled else { return }

            let flusher = startStreamFlushLoop(buffer: buffer) { delta in
                if let idx = exchanges.firstIndex(where: { $0.id == id }) {
                    exchanges[idx].answer += delta
                }
            }
            defer { flusher.cancel() }

            do {
                let raw = try await LLMService.stream(
                    providerID: providerID,
                    prompt: prompt,
                    fast: useFast,
                    timeout: 180
                ) { delta in
                    buffer.append(delta)
                }
                guard !Task.isCancelled else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let citations = CitationParser.extractTimestamps(from: trimmed, maxDuration: duration)
                if let idx = exchanges.firstIndex(where: { $0.id == id }) {
                    exchanges[idx].answer = trimmed
                    exchanges[idx].citations = citations
                    exchanges[idx].elapsedSeconds = Date.now.timeIntervalSince(startedAt)
                    exchanges[idx].isStreaming = false
                }
                app.setAIProviderIssue(nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let msg = MeetingProcessor.enhancementFailureMessage(error, providerID: providerID)
                if MeetingProcessor.looksLikeAuthFailure(error.localizedDescription),
                    let hint = LLMProviders.spec(id: providerID)?.loginHint
                {
                    app.setAIProviderIssue("AI provider isn't signed in. \(hint)")
                }
                if let idx = exchanges.firstIndex(where: { $0.id == id }) {
                    exchanges[idx].error = msg
                    exchanges[idx].isStreaming = false
                }
            }
            activeStartDate = nil
            activeTask = nil
        }
    }
}

/// Cross-meeting Ask sheet with FTS5-ranked retrieval, live streaming, and clickable citations.
struct LibraryAskSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openAISettings) private var openAISettings
    @AppStorage("askFastMode") private var fastMode = true
    let scopeTitle: String
    let meetings: [Meeting]

    @State private var draft = ""
    @State private var exchange: AskExchange?
    @State private var rankedMeetings: [Meeting] = []
    @State private var askTask: Task<Void, Never>?
    @State private var startDate: Date?
    @FocusState private var focused: Bool

    private var maxMeetings: Int { fastMode ? 8 : 15 }
    private var isRunning: Bool { askTask != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Ask \(scopeTitle)")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("· \(min(meetings.count, maxMeetings)) of \(meetings.count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                IconActionButton(systemImage: "xmark", help: "Close", size: 24, iconSize: 10.5) {
                    dismiss()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)

            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let exchange {
                        AskExchangeRow(
                            exchange: exchange,
                            thinkingLabel: "Searching \(scopeTitle) with \(askProviderShortName())…",
                            startDate: exchange.isStreaming ? startDate : nil,
                            renderedMarkdown: CitationParser.linkifyLibraryCitations(
                                in: exchange.answer, meetingCount: rankedMeetings.count),
                            openAISettings: openAISettings.map { fn in { dismiss(); fn() } },
                            onOpenCitationURL: handleCitationURL,
                            onTapCitation: openCitation,
                            onRegenerate: isRunning ? nil : { runAsk(exchange.question) },
                            showDivider: false
                        )
                    } else {
                        AskEmptyStarter(
                            title: "Ask across \(scopeTitle)",
                            subtitle: "Uses local full-text search to pick relevant meetings first, then streams with clickable citations.",
                            starters: MeetingAskService.libraryStarterQuestions,
                            disabled: isRunning,
                            onPick: runAsk
                        )
                        .padding(.top, 4)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            AskComposerBar(
                placeholder: "Ask across \(scopeTitle)…",
                draft: $draft,
                fastMode: $fastMode,
                isRunning: isRunning,
                metaLabel: "\(askProviderShortName()) · FTS5 ranked",
                showClear: exchange != nil && !isRunning,
                focus: $focused,
                onClear: { exchange = nil },
                onStop: {
                    askTask?.cancel()
                    askTask = nil
                    startDate = nil
                    if exchange?.isStreaming == true {
                        exchange?.isStreaming = false
                        if exchange?.answer.isEmpty == true { exchange?.error = "Cancelled." }
                    }
                },
                onSubmit: {
                    let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !q.isEmpty, !isRunning else { return }
                    draft = ""
                    runAsk(q)
                }
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .frame(width: 640, height: 500)
        .background(Theme.canvasBg)
        .preferredColorScheme(.dark)
        .onAppear { focused = true }
        .onDisappear { askTask?.cancel() }
    }

    private func handleCitationURL(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == CitationParser.urlScheme, url.host == "m" else { return .systemAction }
        let parts = url.path.split(separator: "/")
        guard let idxStr = parts.first, let idx = Int(idxStr),
            idx >= 1, idx <= rankedMeetings.count
        else { return .handled }
        let secs = parts.count > 1 ? (Double(parts[1]) ?? 0) : 0
        let target = rankedMeetings[idx - 1]
        openCitation(
            AskCitation(label: target.title, seconds: secs, meetingID: target.id, meetingTitle: target.title))
        return .handled
    }

    private func openCitation(_ citation: AskCitation) {
        guard let mid = citation.meetingID else { return }
        let jump: TranscriptJump? = citation.seconds > 0
            ? TranscriptJump(meetingID: mid, segmentID: nil, seconds: citation.seconds, highlightQuery: nil)
            : nil
        dismiss()
        app.openMeeting(mid, jumpingTo: jump)
    }

    private func runAsk(_ q: String) {
        let allScoped = meetings
        let limitCount = maxMeetings
        let useFast = fastMode
        let scope = scopeTitle
        let db = app.database
        let providerID = LLMProviders.currentID
        let vocabulary = Glossary.current()
        let startedAt = Date.now
        let buffer = StreamChunkBuffer()

        startDate = startedAt
        exchange = AskExchange(
            id: UUID().uuidString, question: q, answer: "", citations: [], isStreaming: true, error: nil)

        askTask = Task {
            let (selected, excerpts): ([Meeting], [String: String]) = await TaskSupport.runDetached(
                priority: .userInitiated
            ) {
                Self.gatherRankedContext(
                    question: q, scopedMeetings: allScoped, limit: limitCount, fast: useFast, database: db)
            }
            guard !Task.isCancelled else { return }
            rankedMeetings = selected

            let prompt = MeetingAskService.buildLibraryPrompt(
                meetings: selected,
                excerptsByMeeting: excerpts,
                scopeTitle: scope,
                question: q,
                vocabulary: vocabulary,
                fast: useFast)

            let flusher = startStreamFlushLoop(buffer: buffer) { delta in
                exchange?.answer += delta
            }
            defer { flusher.cancel() }

            do {
                let raw = try await LLMService.stream(
                    providerID: providerID,
                    prompt: prompt,
                    fast: useFast,
                    timeout: 180
                ) { delta in
                    buffer.append(delta)
                }
                guard !Task.isCancelled else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                exchange?.answer = trimmed
                exchange?.citations = CitationParser.extractLibraryCitations(
                    from: trimmed, meetings: selected)
                exchange?.elapsedSeconds = Date.now.timeIntervalSince(startedAt)
                exchange?.isStreaming = false
                app.setAIProviderIssue(nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                exchange?.error = MeetingProcessor.enhancementFailureMessage(error, providerID: providerID)
                exchange?.isStreaming = false
            }
            startDate = nil
            askTask = nil
        }
    }

    /// Uses FTS5 keyword hits to prioritize the most relevant meetings before
    /// filling any remaining slots with the newest meetings in scope.
    nonisolated private static func gatherRankedContext(
        question: String,
        scopedMeetings: [Meeting],
        limit: Int,
        fast: Bool,
        database: AppDatabase?
    ) -> ([Meeting], [String: String]) {
        let allowedIDs = Set(scopedMeetings.map(\.id))
        var ordered: [Meeting] = []
        var seen = Set<String>()

        if let db = database {
            let keywords = MeetingAskService.queryKeywords(from: question)
            for kw in keywords.prefix(4) {
                guard let hits = try? db.searchMeetingHits(query: kw) else { continue }
                for hit in hits where allowedIDs.contains(hit.meeting.id) && seen.insert(hit.meeting.id).inserted {
                    ordered.append(hit.meeting)
                    if ordered.count >= limit { break }
                }
                if ordered.count >= limit { break }
            }
        }
        for meeting in scopedMeetings where ordered.count < limit && seen.insert(meeting.id).inserted {
            ordered.append(meeting)
        }

        var excerpts: [String: String] = [:]
        if let db = database {
            for m in ordered {
                let hasNotes = !(m.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    || !(m.enhancedNotesMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                let charBudget = hasNotes ? (fast ? 900 : 1_600) : (fast ? 1_800 : 3_200)
                if let segs = try? db.fetchSegments(meetingID: m.id, finalOnly: true), !segs.isEmpty {
                    excerpts[m.id] = MeetingAskService.selectRelevantTranscript(
                        segments: segs, question: question, limit: charBudget)
                }
            }
        }
        return (ordered, excerpts)
    }
}

// MARK: - Shared Ask Subviews & Streaming Buffer

private final class StreamChunkBuffer: Sendable {
    private let storage = Mutex("")

    func append(_ delta: String) {
        storage.withLock { $0 += delta }
    }

    func drain() -> String {
        storage.withLock { current in
            guard !current.isEmpty else { return "" }
            let out = current
            current.removeAll(keepingCapacity: true)
            return out
        }
    }
}

@MainActor
private func startStreamFlushLoop(
    buffer: StreamChunkBuffer,
    onFlush: @escaping @MainActor (String) -> Void
) -> Task<Void, Never> {
    Task { @MainActor in
        while !Task.isCancelled {
            let pending = buffer.drain()
            if !pending.isEmpty { onFlush(pending) }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

private func askProviderShortName() -> String {
    let id = LLMProviders.currentID
    switch id {
    case "claude": return "Claude"
    case "codex": return "Codex"
    case "gemini": return "Gemini"
    case "grok": return "Grok"
    default: return LLMProviders.spec(id: id)?.displayName ?? id
    }
}

private struct AskEmptyStarter: View {
    let title: String
    let subtitle: String
    let starters: [String]
    let disabled: Bool
    let onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textTertiary)
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 185), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(starters, id: \.self) { question in
                    Button { onPick(question) } label: {
                        HStack(spacing: 6) {
                            Text(question)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card(cornerRadius: Theme.radiusS)
                    }
                    .buttonStyle(PressFadeButtonStyle())
                    .hoverHighlight(cornerRadius: Theme.radiusS, strokeOnHover: true)
                    .disabled(disabled)
                }
            }
        }
        .padding(.top, 16)
    }
}

private struct AskExchangeRow: View {
    let exchange: AskExchange
    let thinkingLabel: String
    let startDate: Date?
    let renderedMarkdown: String
    let openAISettings: (() -> Void)?
    let onOpenCitationURL: (URL) -> OpenURLAction.Result
    let onTapCitation: (AskCitation) -> Void
    let onRegenerate: (() -> Void)?
    var showDivider = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(exchange.question)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)

            if let error = exchange.error {
                InlineNoticeBanner(
                    tone: .warning,
                    icon: "exclamationmark.triangle",
                    text: error,
                    actionTitle: openAISettings == nil ? nil : "AI Settings",
                    onAction: openAISettings)
            } else if exchange.isStreaming && exchange.answer.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    ThinkingShimmer(text: thinkingLabel)
                    if let startDate {
                        Spacer(minLength: 4)
                        AskElapsedClock(since: startDate)
                    }
                }
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    MarkdownBlocksView(blocks: MarkdownParser.parse(renderedMarkdown))
                        .environment(\.openURL, OpenURLAction(handler: onOpenCitationURL))

                    if exchange.isStreaming {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 5, height: 5)
                            Text("Streaming…")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary)
                            if let startDate {
                                AskElapsedClock(since: startDate)
                            }
                        }
                    } else {
                        if !exchange.citations.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(exchange.citations) { citation in
                                        Button { onTapCitation(citation) } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: citation.meetingID == nil ? "play.fill" : "arrow.up.right")
                                                    .font(.system(size: citation.meetingID == nil ? 7 : 8.5, weight: .medium))
                                                    .foregroundStyle(Theme.accentLight)
                                                Text(citation.label)
                                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                                    .lineLimit(1)
                                            }
                                            .foregroundStyle(Theme.textSecondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3.5)
                                            .background(Color.white.opacity(0.045), in: Capsule(style: .continuous))
                                            .overlay(Capsule(style: .continuous).stroke(Theme.border, lineWidth: 1))
                                        }
                                        .buttonStyle(PressFadeButtonStyle())
                                        .hoverHighlight(cornerRadius: 12, strokeOnHover: true)
                                        .help("Jump to \(citation.label)")
                                    }
                                }
                            }
                        }

                        HStack(spacing: 4) {
                            StatefulCopyButton(help: "Copy answer") {
                                MeetingExporter.copyToPasteboard(exchange.answer, toast: "Answer copied")
                            }
                            if let onRegenerate {
                                IconActionButton(
                                    systemImage: "arrow.clockwise",
                                    help: "Regenerate",
                                    size: 24,
                                    iconSize: 10.5,
                                    action: onRegenerate)
                            }
                            if let elapsed = exchange.elapsedSeconds {
                                Text(String(format: "%.1fs", elapsed))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.leading, 4)
                            }
                        }
                    }
                }
            }

            if showDivider {
                Rectangle()
                    .fill(Theme.borderSubtle)
                    .frame(height: 1)
                    .padding(.top, 6)
            }
        }
    }
}

private struct AskElapsedClock: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 0.2)) { ctx in
            let secs = max(0, ctx.date.timeIntervalSince(since))
            Text(String(format: "%.1fs", secs))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

private struct AskComposerBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let placeholder: String
    @Binding var draft: String
    @Binding var fastMode: Bool
    let isRunning: Bool
    let metaLabel: String
    let showClear: Bool
    let focus: FocusState<Bool>.Binding
    let onClear: () -> Void
    let onStop: () -> Void
    let onSubmit: () -> Void

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isRunning
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...5)
                .foregroundStyle(Theme.textPrimary)
                .focused(focus)
                .onSubmit { onSubmit() }
                .disabled(isRunning)

            HStack(spacing: 8) {
                Button {
                    fastMode.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: fastMode ? "bolt.fill" : "doc.text.magnifyingglass")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(fastMode ? Theme.accentLight : Theme.textSecondary)
                        Text(fastMode ? "Fast" : "Full")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.05), in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).stroke(Theme.borderSubtle, lineWidth: 1))
                }
                .buttonStyle(PressFadeButtonStyle())
                .help(fastMode
                    ? "Fast mode: low-latency flags + relevant transcript slices. Click for full transcript."
                    : "Full mode: broader transcript context. Click for fast mode.")

                Text(metaLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)

                Spacer()

                if showClear {
                    Button("Clear", action: onClear)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .buttonStyle(.plain)
                        .padding(.trailing, 2)
                }

                if isRunning {
                    Button(action: onStop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.11), in: Circle())
                    }
                    .buttonStyle(PressFadeButtonStyle())
                    .help("Stop")
                    .accessibilityLabel("Stop")
                } else {
                    Button(action: onSubmit) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(canSend ? .white : Theme.textTertiary)
                            .frame(width: 24, height: 24)
                            .background(canSend ? Theme.accent : Color.white.opacity(0.06), in: Circle())
                    }
                    .buttonStyle(PressFadeButtonStyle())
                    .disabled(!canSend)
                    .help("Ask (⏎)")
                    .accessibilityLabel("Ask")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 7)
        .background(Theme.surfaceInput, in: shape)
        .overlay(
            shape
                .stroke(focus.wrappedValue ? Theme.borderFocus : Theme.border, lineWidth: 1)
                .allowsHitTesting(false))
        .animation(reduceMotion ? nil : Theme.springSwap, value: isRunning)
    }
}
