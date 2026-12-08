import SwiftUI

/// Minimal Q&A view inside `MeetingDetailView`, powered by the user's configured
/// local AI CLI subscription. Timestamp citations (`[12:34]`) are clickable and
/// jump directly to the transcript line and audio position.
struct MeetingAskView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    let meeting: Meeting
    let segments: [TranscriptSegment]
    let onJumpToSeconds: (Double) -> Void

    @State private var exchanges: [AskExchange] = []
    @State private var draft = ""
    @State private var activeTask: Task<Void, Never>?
    @FocusState private var inputFocused: Bool

    private var hasContext: Bool {
        !segments.isEmpty
            || !meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var isRunning: Bool {
        activeTask != nil
    }

    private var maxDuration: Double? {
        segments.map(\.endSeconds).filter(\.isFinite).max()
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
                                emptyPrompt
                            } else {
                                ForEach(exchanges) { exchange in
                                    exchangeView(exchange)
                                        .id(exchange.id)
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 24)
                        .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .onChange(of: exchanges.count) {
                        if let last = exchanges.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }

                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
                promptBar
            }
        }
        .background(Theme.canvasBg)
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    private var emptyPrompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ask about this meeting")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Answers use your local \(providerName()) CLI and link directly to transcript timestamps.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textTertiary)
            }
            HStack(spacing: 8) {
                ForEach(MeetingAskService.starterQuestions, id: \.self) { question in
                    Button {
                        ask(question)
                    } label: {
                        Text(question)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Theme.surfaceCard,
                                in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                                    .stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: Theme.radiusS, strokeOnHover: true)
                    .disabled(isRunning)
                }
            }
        }
        .padding(.top, 24)
    }

    private func exchangeView(_ exchange: AskExchange) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(exchange.question)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)

            if exchange.isStreaming {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Thinking with \(providerName())…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.vertical, 4)
            } else if let error = exchange.error {
                HStack(alignment: .center, spacing: 10) {
                    Text(error)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.statusFailed)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let openAISettings {
                        Button("AI Settings") { openAISettings() }
                            .font(.system(size: 11.5, weight: .medium))
                            .granipaSecondaryControl()
                    }
                }
                .padding(12)
                .background(
                    Theme.statusFailed.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous)
                        .stroke(Theme.statusFailed.opacity(0.22), lineWidth: 1))
            } else {
                MarkdownBlocksView(blocks: MarkdownParser.parse(exchange.answer))

                if !exchange.citations.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(exchange.citations) { citation in
                                Button {
                                    onJumpToSeconds(citation.seconds)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 7.5))
                                        Text(citation.label)
                                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    }
                                    .foregroundStyle(Theme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Color.white.opacity(0.05),
                                        in: Capsule(style: .continuous))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(Theme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .hoverHighlight(cornerRadius: 12, strokeOnHover: true)
                                .help("Jump to \(citation.label)")
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Rectangle()
                .fill(Theme.borderSubtle)
                .frame(height: 1)
                .padding(.top, 6)
        }
    }

    private var promptBar: some View {
        HStack(spacing: 8) {
            if !exchanges.isEmpty && !isRunning {
                Button("Clear") {
                    exchanges.removeAll()
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
            HStack(spacing: 8) {
                TextField("Ask a question…", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($inputFocused)
                    .onSubmit { submitDraft() }
                    .disabled(isRunning)
                if isRunning {
                    Button {
                        activeTask?.cancel()
                        activeTask = nil
                        if let idx = exchanges.indices.last, exchanges[idx].isStreaming {
                            exchanges[idx].isStreaming = false
                            exchanges[idx].error = "Cancelled."
                        }
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Stop")
                } else {
                    Button {
                        submitDraft()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(canSend ? .white : Theme.textTertiary)
                            .frame(width: 24, height: 24)
                            .background(
                                canSend ? Theme.accent : Color.white.opacity(0.06),
                                in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("Ask (⏎)")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .background(
                Theme.surfaceInput,
                in: RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous)
                    .stroke(inputFocused ? Theme.borderFocus : Theme.border, lineWidth: 1))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .frame(maxWidth: Theme.maxReadingColumnWidth + 56)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isRunning
    }

    private func submitDraft() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isRunning else { return }
        draft = ""
        ask(q)
    }

    private func ask(_ question: String) {
        let id = UUID().uuidString
        let prior = exchanges
        exchanges.append(
            AskExchange(
                id: id, question: question, answer: "", citations: [], isStreaming: true, error: nil))
        let meeting = self.meeting
        let finalSegments = self.segments.filter(\.isFinal)
        let providerID = UserDefaults.standard.string(forKey: "llmProvider") ?? "claude"
        let vocabulary = Glossary.current()
        let duration = maxDuration

        activeTask = Task {
            let prompt = MeetingAskService.buildMeetingPrompt(
                meeting: meeting,
                segments: finalSegments.isEmpty ? self.segments : finalSegments,
                question: question,
                history: prior,
                vocabulary: vocabulary)
            do {
                let raw = try await LLMService.generate(
                    providerID: providerID, prompt: prompt, timeout: 180)
                guard !Task.isCancelled else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let citations = CitationParser.extractTimestamps(
                    from: trimmed, maxDuration: duration)
                if let idx = exchanges.firstIndex(where: { $0.id == id }) {
                    exchanges[idx].answer = trimmed
                    exchanges[idx].citations = citations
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
            activeTask = nil
        }
    }

    private func providerName() -> String {
        let id = UserDefaults.standard.string(forKey: "llmProvider") ?? "claude"
        return LLMProviders.spec(id: id)?.displayName ?? id
    }
}

/// Cross-meeting Ask sheet opened from Home or a specific folder.
struct LibraryAskSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openAISettings) private var openAISettings
    let scopeTitle: String
    let meetings: [Meeting]

    @State private var question = ""
    @State private var answer: String?
    @State private var citations: [AskCitation] = []
    @State private var error: String?
    @State private var isRunning = false
    @State private var askTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var scopedMeetings: [Meeting] {
        Array(meetings.prefix(15))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Ask \(scopeTitle)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("· \(scopedMeetings.count) recent")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight(cornerRadius: 6)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isRunning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Searching \(scopedMeetings.count) meetings…")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.top, 16)
                    } else if let error {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.statusFailed)
                            if let openAISettings {
                                Button("Open AI Settings") {
                                    dismiss()
                                    openAISettings()
                                }
                                .font(.system(size: 12, weight: .medium))
                                .granipaSecondaryControl()
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Theme.statusFailed.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: Theme.radiusS, style: .continuous))
                    } else if let answer {
                        MarkdownBlocksView(blocks: MarkdownParser.parse(answer))
                        if !citations.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Sources")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 180), spacing: 6)],
                                    alignment: .leading,
                                    spacing: 6
                                ) {
                                    ForEach(citations) { citation in
                                        Button {
                                            guard let mid = citation.meetingID else { return }
                                            let jump: TranscriptJump? =
                                                citation.seconds > 0
                                                ? TranscriptJump(
                                                    meetingID: mid,
                                                    segmentID: nil,
                                                    seconds: citation.seconds,
                                                    highlightQuery: nil)
                                                : nil
                                            dismiss()
                                            app.openMeeting(mid, jumpingTo: jump)
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: "arrow.up.right")
                                                    .font(.system(size: 9.5))
                                                Text(citation.label)
                                                    .font(.system(size: 11.5, weight: .medium))
                                                    .lineLimit(1)
                                            }
                                            .foregroundStyle(Theme.textSecondary)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                Theme.surfaceCard,
                                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .stroke(Theme.border, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                        .hoverHighlight(cornerRadius: 7, strokeOnHover: true)
                                    }
                                }
                            }
                            .padding(.top, 8)
                        }
                    } else {
                        Text("Ask across summaries, notes, and transcripts in \(scopeTitle). Citations open the matching meeting.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.top, 12)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            HStack(spacing: 8) {
                TextField("Ask across \(scopeTitle)…", text: $question)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .focused($focused)
                    .onSubmit { runAsk() }
                    .disabled(isRunning)
                Button(isRunning ? "Stop" : "Ask") {
                    if isRunning {
                        askTask?.cancel()
                        askTask = nil
                        isRunning = false
                    } else {
                        runAsk()
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .granipaPrimaryControl()
                .disabled(!isRunning && question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 600, height: 460)
        .background(Theme.canvasBg)
        .preferredColorScheme(.dark)
        .onAppear { focused = true }
        .onDisappear { askTask?.cancel() }
    }

    private func runAsk() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isRunning else { return }
        let targetMeetings = scopedMeetings
        let scope = scopeTitle
        let db = app.database
        let providerID = UserDefaults.standard.string(forKey: "llmProvider") ?? "claude"
        let vocabulary = Glossary.current()

        isRunning = true
        error = nil
        answer = nil
        citations = []

        askTask = Task {
            let excerpts: [String: String] = await Task.detached(priority: .utility) {
                guard let db else { return [:] }
                var map: [String: String] = [:]
                for m in targetMeetings {
                    let hasSummary = !(m.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    let hasEnhanced = !(m.enhancedNotesMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    // Load full transcript snippet when a meeting lacks AI notes, or brief context otherwise.
                    let limit = (hasSummary || hasEnhanced) ? 1_200 : 3_200
                    if let segs = try? db.fetchSegments(meetingID: m.id, finalOnly: true), !segs.isEmpty {
                        map[m.id] = String(EnhancementService.transcriptText(segments: segs).prefix(limit))
                    }
                }
                return map
            }.value
            guard !Task.isCancelled else { return }
            let prompt = MeetingAskService.buildLibraryPrompt(
                meetings: targetMeetings,
                excerptsByMeeting: excerpts,
                scopeTitle: scope,
                question: q,
                vocabulary: vocabulary)
            do {
                let raw = try await LLMService.generate(
                    providerID: providerID, prompt: prompt, timeout: 180)
                guard !Task.isCancelled else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                answer = trimmed
                citations = CitationParser.extractLibraryCitations(
                    from: trimmed, meetings: targetMeetings)
                app.setAIProviderIssue(nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.error = MeetingProcessor.enhancementFailureMessage(error, providerID: providerID)
            }
            isRunning = false
            askTask = nil
        }
    }
}
