import SwiftUI
import Synchronization

/// Single-meeting Ask AI workspace with persisted thread history (`v12-ask-history`),
/// live token streaming, inline provider switcher, `zertyn-ui` 3×3 pixel loader,
/// and collapsible clickable `[12:34]` citations.
struct MeetingAskView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AskPreferences.fastModeKey) private var fastMode = true
    @AppStorage(AskPreferences.manualControlsKey) private var manualControls = false
    @AppStorage(AskPreferences.transcriptScopeKey) private var transcriptScopeRaw = AskTranscriptScope.full.rawValue
    @AppStorage("llmProvider") private var providerID = "claude"
    let meeting: Meeting
    let segments: [TranscriptSegment]
    var audioUsable = true
    @Binding var pendingQuestion: String?
    let onJumpToSeconds: (Double) -> Void

    @State private var transcriptStats: (characters: Int, words: Int, duration: Double?)?
    @State private var threads: [AskThread] = []
    @State private var activeThreadID = UUID().uuidString
    @State private var exchanges: [AskExchange] = []
    @State private var showHistory = false
    @State private var draft = ""
    @State private var selectedModel = ""
    @State private var selectedEffort: LLMReasoningEffort = .auto
    @State private var selectedSpeedTier: LLMSpeedTier = .auto
    @State private var availableModels: [String] = []
    @State private var activeTask: Task<Void, Never>?
    @State private var activeStartDate: Date?
    @FocusState private var inputFocused: Bool

    private var transcriptScope: AskTranscriptScope {
        AskTranscriptScope(rawValue: transcriptScopeRaw) ?? .full
    }

    private var transcriptScopeBinding: Binding<AskTranscriptScope> {
        Binding(
            get: { transcriptScope },
            set: { transcriptScopeRaw = $0.rawValue })
    }

    private var effectiveScope: AskTranscriptScope {
        manualControls ? transcriptScope : (fastMode ? .relevant : .full)
    }

    private var scopeKey: String { AskThread.meetingScopeKey(meeting.id) }
    private var isRunning: Bool { activeTask != nil }

    private var hasContext: Bool {
        !segments.isEmpty
            || !meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var maxDuration: Double? {
        if let transcriptStats { return transcriptStats.duration }
        return segments.lazy.map(\.endSeconds).filter(\.isFinite).max()
    }

    private var contextBadge: String {
        guard let stats = transcriptStats else { return segments.isEmpty ? "Notes only" : "Transcript" }
        let wordPart: String? = stats.words >= 1_000
            ? String(format: "%.1fk words", Double(stats.words) / 1_000)
            : (stats.words > 0 ? "\(stats.words) words" : nil)
        if let dur = maxDuration, dur >= 60 {
            let mins = "\(Int((dur / 60).rounded())) min transcript"
            return wordPart.map { "\(mins) · \($0)" } ?? mins
        }
        return segments.isEmpty ? "Notes only" : "Transcript · " + (wordPart ?? "\(segments.count) lines")
    }

    private var scopeHelpText: String {
        if effectiveScope == .full {
            if let stats = transcriptStats, stats.characters <= MeetingAskService.fullContextCharacters {
                return "Full: reads the whole transcript, the notes and the tasks"
            }
            return "Full: reads up to about 6 hours of transcript, the notes and the tasks"
        }
        return "\(manualControls ? "Part" : "Fast"): reads the parts of the transcript that match your question, the notes and the tasks"
    }

    private var activeLoadingLabel: String {
        askThinkingLabel(
            providerID: providerID,
            model: manualControls ? selectedModel : nil,
            effort: manualControls ? selectedEffort : nil,
            speedTier: manualControls ? selectedSpeedTier : nil)
    }

    var body: some View {
        Group {
            if !hasContext {
                EmptyStateView(
                    icon: "sparkles",
                    title: "Nothing to ask yet",
                    message: OverviewPresentation.noTextMessage(
                        hasAudio: meeting.hasAudio, audioUsable: audioUsable)
                        ?? "Record the meeting or write something in My notes first. Then you can ask about it here.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    if showHistory {
                        AskHistoryRail(
                            threads: threads,
                            activeThreadID: activeThreadID,
                            showScope: false,
                            onNew: startNewThread,
                            onSelect: selectThread,
                            onDelete: deleteThread
                        )
                        .frame(width: 224)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                        Rectangle().fill(Theme.borderSubtle).frame(width: 1)
                    }

                    VStack(spacing: 0) {
                        meetingAskSubbar
                        Rectangle().fill(Theme.borderSubtle).frame(height: 1)

                        conversationCanvas

                        AskPromptComposer(
                            placeholder: "Ask a question about this meeting…",
                            draft: $draft,
                            fastMode: $fastMode,
                            manualControls: manualControls,
                            transcriptScope: transcriptScopeBinding,
                            providerID: $providerID,
                            selectedModel: Binding(
                                get: { selectedModel },
                                set: { newValue in
                                    selectedModel = newValue
                                    AskPreferences.setSavedModel(newValue, for: providerID)
                                    selectedSpeedTier = AskPreferences.savedSpeedTier(
                                        for: providerID, model: newValue)
                                }),
                            selectedEffort: Binding(
                                get: { selectedEffort },
                                set: { newValue in
                                    selectedEffort = newValue
                                    AskPreferences.setSavedEffort(newValue, for: providerID)
                                }),
                            selectedSpeedTier: Binding(
                                get: { selectedSpeedTier },
                                set: { newValue in
                                    selectedSpeedTier = newValue
                                    AskPreferences.setSavedSpeedTier(newValue, for: providerID)
                                }),
                            availableModels: availableModels,
                            scopeHelp: scopeHelpText,
                            isRunning: isRunning,
                            focus: $inputFocused,
                            onStop: { cancelActive(markCancelled: true) },
                            onSubmit: submitDraft
                        )
                        .padding(.horizontal, 28)
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                        .frame(maxWidth: Theme.maxReadingColumnWidth)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        }
        .background(Theme.canvasBg)
        .task(id: segments) {
            // Streaming responses and keystrokes must not recount the whole meeting.
            let source = segments
            let stats = await TaskSupport.runDetached {
                let counts = MeetingAskService.transcriptStats(segments: source)
                let duration = source.lazy.map(\.endSeconds).filter(\.isFinite).max()
                return (counts.characters, counts.words, duration)
            }
            guard !Task.isCancelled else { return }
            transcriptStats = stats
        }
        .task(id: meeting.id) {
            loadThreads(selectLatest: true)
            inputFocused = true
            if let question = pendingQuestion {
                pendingQuestion = nil
                loadSavedModel()
                ask(question)
            }
        }
        .task(id: "\(manualControls)|\(providerID)") {
            loadSavedModel()
            guard manualControls else {
                availableModels = []
                return
            }
            let pid = providerID
            let models = await TaskSupport.runDetached(priority: .utility) {
                await LLMProviders.availableModels(for: pid)
            }
            guard !Task.isCancelled, providerID == pid else { return }
            availableModels = models
        }
        .onDisappear { cancelActive(markCancelled: false) }
    }

    private var meetingAskSubbar: some View {
        HStack(spacing: 8) {
            Button {
                if reduceMotion { showHistory.toggle() }
                else { withAnimation(Theme.easeOutCurve) { showHistory.toggle() } }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .medium))
                    Text("History")
                        .font(.system(size: 12, weight: .medium))
                    if !threads.isEmpty {
                        Text("\(threads.count)")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.06), in: Capsule())
                    }
                }
                .foregroundStyle(showHistory ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    showHistory ? Theme.fillSubtle : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFadeButtonStyle())
            .hoverHighlight(cornerRadius: 6)
            .help(showHistory ? "Hide past conversations" : "Show past conversations")

            Text("·")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
            Text(contextBadge)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)

            Spacer()

            if !exchanges.isEmpty && !isRunning {
                Button {
                    startNewThread()
                } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressFadeButtonStyle())
                .hoverHighlight(cornerRadius: 6)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 8)
        .frame(maxWidth: Theme.maxReadingColumnWidth)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private var conversationCanvas: some View {
        if exchanges.isEmpty {
            VStack(spacing: 0) {
                Spacer(minLength: 12)
                AskStarterPanel(
                    title: "Ask about this meeting",
                    subtitle: "Answers come from the transcript and your notes, and link to the moment it was said.",
                    starters: [
                        ("checkmark.seal", "What were the key decisions?"),
                        ("exclamationmark.circle", "Any open risks or blockers?"),
                        ("arrow.turn.down.right", "What are the main follow-ups and owners?"),
                    ],
                    disabled: isRunning,
                    onPick: ask
                )
                .frame(maxWidth: 520)
                .padding(.horizontal, 28)
                Spacer(minLength: 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(exchanges) { exchange in
                            let tasks = exchange.isStreaming
                                ? []
                                : AskDeliverables.extractActionItems(from: exchange.answer)
                            AskExchangeCard(
                                exchange: exchange,
                                loadingLabel: activeLoadingLabel,
                                startDate: exchange.isStreaming ? activeStartDate : nil,
                                renderedMarkdown: CitationParser.linkifyTimestamps(
                                    in: exchange.answer, maxDuration: maxDuration),
                                openAISettings: openAISettings,
                                onOpenCitationURL: handleCitationURL,
                                onTapCitation: { onJumpToSeconds($0.seconds) },
                                onRegenerate: isRunning ? nil : { ask(exchange.question) },
                                saveToNotesTitle: "Add to Notes",
                                onSaveToNotes: {
                                    app.appendToMeetingNotes(
                                        meetingID: meeting.id,
                                        heading: exchange.question,
                                        markdown: exchange.answer)
                                },
                                onExportMarkdown: {
                                    MeetingExporter.exportMarkdownDeliverable(
                                        suggestedTitle: "\(meeting.title) - \(exchange.question)",
                                        markdown: "# \(exchange.question)\n\n\(exchange.answer)\n")
                                },
                                extractedTasks: tasks,
                                onAddTasks: { items in
                                    _ = app.appendActionItems(items, toMeetingID: meeting.id)
                                }
                            )
                            .id(exchange.id)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .id(AskScroll.end)
                }
                .followsLastAnswer(exchanges, proxy)
            }
        }
    }

    private func loadSavedModel() {
        let savedModel = AskPreferences.savedModel(for: providerID)
        selectedModel = savedModel
        selectedEffort = AskPreferences.savedEffort(for: providerID)
        selectedSpeedTier = AskPreferences.savedSpeedTier(for: providerID, model: savedModel)
    }

    private func loadThreads(selectLatest: Bool) {
        guard let db = app.database else { return }
        threads = (try? db.fetchAskThreads(scopeKey: scopeKey, limit: AskHistory.limit)) ?? []
        if selectLatest, let first = threads.first, exchanges.isEmpty {
            activeThreadID = first.id
            exchanges = ((try? db.fetchAskMessages(threadID: first.id)) ?? []).map { $0.toExchange() }
        }
    }

    private func startNewThread() {
        cancelActive(markCancelled: false)
        activeThreadID = UUID().uuidString
        exchanges = []
        inputFocused = true
    }

    private func selectThread(_ thread: AskThread) {
        cancelActive(markCancelled: false)
        activeThreadID = thread.id
        exchanges = ((try? app.database?.fetchAskMessages(threadID: thread.id)) ?? [])
            .map { $0.toExchange() }
        inputFocused = true
    }

    private func deleteThread(_ thread: AskThread) {
        try? app.database?.deleteAskThread(id: thread.id)
        threads.removeAll { $0.id == thread.id }
        if activeThreadID == thread.id {
            if let next = threads.first {
                selectThread(next)
            } else {
                startNewThread()
            }
        }
        app.noteAskHistoryChanged()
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
        let threadID = activeThreadID
        let prior = exchanges
        let useManual = manualControls
        let scope = effectiveScope
        let useFast = !useManual && fastMode
        let selectedProvider = providerID
        let chosenModel: String? = useManual ? AskPreferences.normalizedModel(selectedModel) : nil
        let chosenEffort: LLMReasoningEffort? = useManual ? selectedEffort : nil
        let chosenSpeedTier: LLMSpeedTier? = useManual ? selectedSpeedTier : nil
        let timeout = AskPreferences.recommendedTimeout(scope: scope, effort: chosenEffort)
        let startedAt = Date.now
        activeStartDate = startedAt
        exchanges.append(
            AskExchange(
                id: id, question: question, answer: "", citations: [],
                isStreaming: true, providerID: selectedProvider, error: nil))

        let meeting = self.meeting
        let finals = self.segments.filter(\.isFinal)
        let sourceSegments = finals.isEmpty ? self.segments : finals
        let vocabulary = Glossary.current()
        let duration = maxDuration
        let db = app.database
        let key = scopeKey
        let buffer = StreamChunkBuffer()

        activeTask = Task {
            let prompt = await TaskSupport.runDetached(priority: .userInitiated) {
                MeetingAskService.buildMeetingPrompt(
                    meeting: meeting,
                    segments: sourceSegments,
                    question: question,
                    history: prior,
                    vocabulary: vocabulary,
                    fast: useFast,
                    transcriptScope: scope)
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
                    providerID: selectedProvider,
                    prompt: prompt,
                    fast: useFast,
                    model: chosenModel,
                    effort: chosenEffort,
                    speedTier: chosenSpeedTier,
                    timeout: timeout
                ) { buffer.append($0) }
                guard !Task.isCancelled else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let citations = CitationParser.extractTimestamps(from: trimmed, maxDuration: duration)
                let elapsed = Date.now.timeIntervalSince(startedAt)
                if let idx = exchanges.firstIndex(where: { $0.id == id }) {
                    exchanges[idx].answer = trimmed
                    exchanges[idx].citations = citations
                    exchanges[idx].elapsedSeconds = elapsed
                    exchanges[idx].providerID = selectedProvider
                    exchanges[idx].isStreaming = false
                    let completed = exchanges[idx]
                    if let db {
                        _ = try? db.saveAskExchange(
                            threadID: threadID,
                            scopeKey: key,
                            meetingID: meeting.id,
                            scopeTitle: meeting.title,
                            exchange: completed,
                            providerID: selectedProvider)
                        threads = (try? db.fetchAskThreads(scopeKey: key, limit: AskHistory.limit)) ?? threads
                        app.noteAskHistoryChanged()
                    }
                }
                app.setAIProviderIssue(nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let msg = MeetingProcessor.enhancementFailureMessage(error, providerID: selectedProvider)
                if MeetingProcessor.looksLikeAuthFailure(error.localizedDescription),
                    let hint = LLMProviders.spec(id: selectedProvider)?.loginHint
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

/// Cross-meeting Ask AI studio modal with collapsible persisted thread history,
/// multi-turn conversations, inline provider selector, and clickable citations.
struct LibraryAskSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openAISettings) private var openAISettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AskPreferences.fastModeKey) private var fastMode = true
    @AppStorage(AskPreferences.manualControlsKey) private var manualControls = false
    @AppStorage(AskPreferences.transcriptScopeKey) private var transcriptScopeRaw = AskTranscriptScope.full.rawValue
    @AppStorage("llmProvider") private var providerID = "claude"
    let scopeTitle: String
    var folderID: String? = nil
    let meetings: [Meeting]
    /// Why there is nothing to ask about, from `AskScope`.
    let blocked: String?

    @State private var threads: [AskThread] = []
    @State private var activeThreadID = UUID().uuidString
    @State private var exchanges: [AskExchange] = []
    @State private var rankedMeetingsByExchange: [String: [Meeting]] = [:]
    @State private var showHistory = true
    @State private var draft = ""
    @State private var selectedModel = ""
    @State private var selectedEffort: LLMReasoningEffort = .auto
    @State private var selectedSpeedTier: LLMSpeedTier = .auto
    @State private var availableModels: [String] = []
    @State private var pinnedMeetingIDs: Set<String> = []
    @State private var showMeetingPicker = false
    @State private var meetingPickerQuery = ""
    @State private var askTask: Task<Void, Never>?
    @State private var startDate: Date?
    @FocusState private var focused: Bool

    private var transcriptScope: AskTranscriptScope {
        AskTranscriptScope(rawValue: transcriptScopeRaw) ?? .full
    }

    private var transcriptScopeBinding: Binding<AskTranscriptScope> {
        Binding(
            get: { transcriptScope },
            set: { transcriptScopeRaw = $0.rawValue })
    }

    private var effectiveScope: AskTranscriptScope {
        manualControls ? transcriptScope : (fastMode ? .relevant : .full)
    }

    private var pinnedMeetings: [Meeting] {
        meetings.filter { pinnedMeetingIDs.contains($0.id) }
    }

    private var filteredPickerMeetings: [Meeting] {
        let q = meetingPickerQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return meetings }
        return meetings.filter {
            $0.title.lowercased().contains(q)
                || ($0.summary?.lowercased().contains(q) ?? false)
        }
    }

    private var activeLibraryLoadingLabel: String {
        // Looking through the library takes a moment; the AI, all the rest.
        guard let chosen = exchanges.last.flatMap({ rankedMeetingsByExchange[$0.id] }) else {
            return "Finding the meetings to read…"
        }
        return "\(askProviderLabel(providerID)) is reading \(chosen.count == 1 ? "1 meeting" : "\(chosen.count) meetings")…"
    }

    private var libraryScopeHelp: String {
        let pinnedCount = pinnedMeetings.count
        if pinnedCount > 0 {
            let noun = pinnedCount == 1 ? "chosen meeting" : "\(pinnedCount) chosen meetings"
            return effectiveScope == .full
                ? "Full: reads up to about 6 hours of transcript from the \(noun)"
                    + (pinnedCount == 1 ? "" : ", shared equally")
                : "\(partName): reads the key parts of the \(noun)"
        }
        return effectiveScope == .full
            ? "Full: reads more of each transcript, in up to 20 meetings"
            : "\(partName): reads the key parts of up to 8 meetings"
    }

    private var partName: String { manualControls ? "Part" : "Fast" }
    private var maxMeetings: Int { effectiveScope == .full ? 20 : 8 }
    private var isRunning: Bool { askTask != nil }
    private var scopeKey: String { AskThread.libraryScopeKey(folderID: folderID) }

    var body: some View {
        HStack(spacing: 0) {
            if showHistory && !threads.isEmpty {
                AskHistoryRail(
                    threads: threads,
                    activeThreadID: activeThreadID,
                    showScope: true,
                    onNew: startNewThread,
                    onSelect: selectThread,
                    onDelete: deleteThread
                )
                .frame(width: 228)
                .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                Rectangle().fill(Theme.borderSubtle).frame(width: 1)
            }

            VStack(spacing: 0) {
                modalHeader
                Rectangle().fill(Theme.borderSubtle).frame(height: 1)

                if exchanges.isEmpty {
                    VStack(spacing: 0) {
                        Spacer(minLength: 16)
                        AskStarterPanel(
                            title: "What do you want to know?",
                            subtitle: blocked ?? (pinnedMeetings.isEmpty
                                ? "Looks through the notes and transcripts of \(meetings.count == 1 ? "your meeting" : "\(meetings.count) meetings"). To ask about only some, choose them above."
                                : "Looks only at the \(pinnedMeetings.count == 1 ? "meeting" : "\(pinnedMeetings.count) meetings") you chose."),
                            starters: [
                                ("sparkles", "Summarize the key decisions from this week"),
                                ("calendar.badge.clock", "Which open tasks have a deadline?"),
                                ("arrow.triangle.2.circlepath", "Are there any recurring blockers or risks?"),
                            ],
                            disabled: isRunning || blocked != nil,
                            onPick: runAsk
                        )
                        .frame(maxWidth: 460)
                        .padding(.horizontal, 24)
                        Spacer(minLength: 16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 22) {
                                ForEach(exchanges) { item in
                                    let scoped = rankedMeetingsByExchange[item.id] ?? []
                                    let singleTargetID: String? = scoped.count == 1 ? scoped.first?.id : nil
                                    let tasks: [ActionItem] = (!item.isStreaming && singleTargetID != nil)
                                        ? AskDeliverables.extractActionItems(from: item.answer)
                                        : []
                                    AskExchangeCard(
                                        exchange: item,
                                        loadingLabel: activeLibraryLoadingLabel,
                                        startDate: item.isStreaming ? startDate : nil,
                                        renderedMarkdown: scoped.isEmpty
                                            ? item.answer
                                            : CitationParser.linkifyLibraryCitations(
                                                in: item.answer, meetingCount: scoped.count),
                                        openAISettings: openAISettings.map { fn in { dismiss(); fn() } },
                                        onOpenCitationURL: { url in handleCitationURL(url, scoped: scoped) },
                                        onTapCitation: openCitation,
                                        onRegenerate: isRunning ? nil : { runAsk(item.question) },
                                        saveToNotesTitle: "Save as Note",
                                        onSaveToNotes: {
                                            let sources = Set(item.citations.compactMap(\.meetingID) + [singleTargetID].compactMap { $0 })
                                            app.createNoteFromAsk(title: item.question, markdown: item.answer, sources: sources)
                                        },
                                        onExportMarkdown: {
                                            MeetingExporter.exportMarkdownDeliverable(
                                                suggestedTitle: item.question,
                                                markdown: "# \(item.question)\n\n\(item.answer)\n")
                                        },
                                        extractedTasks: tasks,
                                        onAddTasks: singleTargetID.map { mid in
                                            { items in _ = app.appendActionItems(items, toMeetingID: mid) }
                                        }
                                    )
                                    .id(item.id)
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(AskScroll.end)
                        }
                        .followsLastAnswer(exchanges, proxy)
                    }
                }

                if !pinnedMeetings.isEmpty {
                    pinnedMeetingsStrip
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                }

                AskPromptComposer(
                    placeholder: pinnedMeetings.isEmpty
                        ? (folderID == nil ? "Ask about all your meetings…" : "Ask about \(scopeTitle)…")
                        : "Ask about the \(pinnedMeetings.count == 1 ? "meeting" : "\(pinnedMeetings.count) meetings") you chose…",
                    draft: $draft,
                    fastMode: $fastMode,
                    manualControls: manualControls,
                    transcriptScope: transcriptScopeBinding,
                    providerID: $providerID,
                    selectedModel: Binding(
                        get: { selectedModel },
                        set: { newValue in
                            selectedModel = newValue
                            AskPreferences.setSavedModel(newValue, for: providerID)
                            selectedSpeedTier = AskPreferences.savedSpeedTier(
                                for: providerID, model: newValue)
                        }),
                    selectedEffort: Binding(
                        get: { selectedEffort },
                        set: { newValue in
                            selectedEffort = newValue
                            AskPreferences.setSavedEffort(newValue, for: providerID)
                        }),
                    selectedSpeedTier: Binding(
                        get: { selectedSpeedTier },
                        set: { newValue in
                            selectedSpeedTier = newValue
                            AskPreferences.setSavedSpeedTier(newValue, for: providerID)
                        }),
                    availableModels: availableModels,
                    scopeHelp: libraryScopeHelp,
                    isRunning: isRunning,
                    focus: $focused,
                    onStop: cancelActive,
                    onSubmit: {
                        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty, !isRunning else { return }
                        draft = ""
                        runAsk(q)
                    }
                )
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
        }
        .frame(width: threads.isEmpty || !showHistory ? 640 : 840, height: 560)
        .background(Theme.canvasBg)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : Theme.easeOutCurve, value: showHistory && !threads.isEmpty)
        .onAppear {
            loadHistory()
            focused = true
        }
        .task(id: "\(manualControls)|\(providerID)") {
            let savedModel = AskPreferences.savedModel(for: providerID)
            selectedModel = savedModel
            selectedEffort = AskPreferences.savedEffort(for: providerID)
            selectedSpeedTier = AskPreferences.savedSpeedTier(for: providerID, model: savedModel)
            if let question = app.pendingQuestion {
                app.pendingQuestion = nil
                runAsk(question)
            }
            guard manualControls else {
                availableModels = []
                return
            }
            let pid = providerID
            let models = await TaskSupport.runDetached(priority: .utility) {
                await LLMProviders.availableModels(for: pid)
            }
            guard !Task.isCancelled, providerID == pid else { return }
            availableModels = models
        }
        .onDisappear { askTask?.cancel() }
    }

    private var modalHeader: some View {
        HStack(spacing: 8) {
            if !threads.isEmpty {
                IconActionButton(
                    systemImage: "sidebar.left",
                    help: showHistory ? "Hide history" : "Show history",
                    size: 26,
                    iconSize: 12,
                    isActive: showHistory
                ) {
                    if reduceMotion { showHistory.toggle() }
                    else { withAnimation(Theme.easeOutCurve) { showHistory.toggle() } }
                }
            }
            Image(systemName: "sparkles")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.accentLight)
            Text("Ask AI")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(scopeTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(Theme.surfaceCard, in: Capsule(style: .continuous))
                .overlay(Capsule(style: .continuous).stroke(Theme.border, lineWidth: 1))
                .lineLimit(1)
            meetingPickerButton
            Spacer()
            if !exchanges.isEmpty && !isRunning {
                IconActionButton(
                    systemImage: "square.and.pencil",
                    help: "New conversation",
                    size: 26,
                    iconSize: 11.5,
                    action: startNewThread)
            }
            IconActionButton(systemImage: "xmark", help: "Close (Esc)", size: 26, iconSize: 10.5) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var meetingPickerButton: some View {
        let count = pinnedMeetings.count
        let active = count > 0
        return Button {
            showMeetingPicker.toggle()
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: active ? "checkmark" : "line.3.horizontal.decrease")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(active ? "\(count) chosen" : "Choose meetings")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(active ? Theme.accentLight : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                active ? Theme.accent.opacity(0.14) : Theme.surfaceCard,
                in: Capsule(style: .continuous))
            .overlay(
                Capsule(style: .continuous)
                    .stroke(active ? Theme.accent.opacity(0.38) : Theme.border, lineWidth: 1))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(PressFadeButtonStyle())
        .disabled(blocked != nil)
        .help(blocked ?? "Ask about only some meetings")
        .popover(isPresented: $showMeetingPicker, arrowEdge: .bottom) {
            meetingPickerPopover
        }
    }

    private var pinnedMeetingsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(pinnedMeetings) { item in
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Theme.accentLight)
                        Text(item.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary.opacity(0.9))
                            .lineLimit(1)
                            .frame(maxWidth: 170)
                        Button {
                            pinnedMeetingIDs.remove(item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 14, height: 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Leave out \(item.title)")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 5)
                    .frame(height: 24)
                    .background(Theme.surfaceCard, in: Capsule(style: .continuous))
                    .overlay(Capsule(style: .continuous).stroke(Theme.border, lineWidth: 1))
                }
                if pinnedMeetings.count > 1 {
                    Button("Clear") {
                        pinnedMeetingIDs.removeAll()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 4)
                }
            }
        }
    }

    private var meetingPickerPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SearchFieldBar(
                    placeholder: "Filter meetings…",
                    text: $meetingPickerQuery,
                    height: 28)
                if !pinnedMeetingIDs.isEmpty {
                    Button("Clear") {
                        pinnedMeetingIDs.removeAll()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .buttonStyle(.plain)
                }
            }

            Text("Choose the meetings to ask about. With none chosen, it looks through all of them.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            if filteredPickerMeetings.isEmpty {
                Text("No matching meetings")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredPickerMeetings) { item in
                            let selected = pinnedMeetingIDs.contains(item.id)
                            Button {
                                if selected {
                                    pinnedMeetingIDs.remove(item.id)
                                } else {
                                    pinnedMeetingIDs.insert(item.id)
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(selected ? Theme.accentLight : Theme.textTertiary)
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(item.title)
                                            .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? Theme.accent.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverHighlight(cornerRadius: 7)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 340, height: 360)
        .background(Theme.cardElevated)
        .preferredColorScheme(.dark)
    }

    private func loadHistory() {
        threads = (try? app.database?.fetchLibraryAskThreads(limit: AskHistory.limit)) ?? []
        showHistory = !threads.isEmpty
    }

    private func startNewThread() {
        askTask?.cancel()
        askTask = nil
        startDate = nil
        activeThreadID = UUID().uuidString
        exchanges = []
        rankedMeetingsByExchange = [:]
        focused = true
    }

    private func selectThread(_ thread: AskThread) {
        askTask?.cancel()
        askTask = nil
        startDate = nil
        activeThreadID = thread.id
        exchanges = ((try? app.database?.fetchAskMessages(threadID: thread.id)) ?? [])
            .map { $0.toExchange() }
        focused = true
    }

    private func deleteThread(_ thread: AskThread) {
        try? app.database?.deleteAskThread(id: thread.id)
        threads.removeAll { $0.id == thread.id }
        if activeThreadID == thread.id {
            if let next = threads.first { selectThread(next) } else { startNewThread() }
        }
        app.noteAskHistoryChanged()
    }

    private func cancelActive() {
        askTask?.cancel()
        askTask = nil
        startDate = nil
        if let idx = exchanges.indices.last, exchanges[idx].isStreaming {
            exchanges[idx].isStreaming = false
            if exchanges[idx].answer.isEmpty { exchanges[idx].error = "Cancelled." }
        }
    }

    private func handleCitationURL(_ url: URL, scoped: [Meeting]) -> OpenURLAction.Result {
        guard url.scheme == CitationParser.urlScheme, url.host == "m" else { return .systemAction }
        let parts = url.path.split(separator: "/")
        guard let idxStr = parts.first, let idx = Int(idxStr),
            idx >= 1, idx <= scoped.count
        else { return .handled }
        let secs = parts.count > 1 ? (Double(parts[1]) ?? 0) : 0
        let target = scoped[idx - 1]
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
        guard blocked == nil else { return }
        let exchangeID = UUID().uuidString
        let threadID = activeThreadID
        let allScoped = meetings
        let pinnedSnapshot = Set(pinnedMeetings.map(\.id))
        let isPinnedQuery = !pinnedSnapshot.isEmpty
        let useManual = manualControls
        let scopeMode = effectiveScope
        let useFast = !useManual && fastMode
        let limitCount = maxMeetings
        let scope = scopeTitle
        let key = scopeKey
        let db = app.database
        let selectedProvider = providerID
        let chosenModel: String? = useManual ? AskPreferences.normalizedModel(selectedModel) : nil
        let chosenEffort: LLMReasoningEffort? = useManual ? selectedEffort : nil
        let chosenSpeedTier: LLMSpeedTier? = useManual ? selectedSpeedTier : nil
        let timeout = AskPreferences.recommendedTimeout(scope: scopeMode, effort: chosenEffort)
        let vocabulary = Glossary.current()
        let historyLimit = scopeMode == .full ? 4 : 2
        let prior = exchanges.filter { !$0.answer.isEmpty && $0.error == nil }.suffix(historyLimit)
        let startedAt = Date.now
        let buffer = StreamChunkBuffer()

        startDate = startedAt
        exchanges.append(
            AskExchange(
                id: exchangeID, question: q, answer: "", citations: [],
                isStreaming: true, providerID: selectedProvider, error: nil))

        askTask = Task {
            let (selected, excerpts): ([Meeting], [String: String]) = await TaskSupport.runDetached(
                priority: .userInitiated
            ) {
                MeetingAskService.gatherLibraryContext(
                    question: q,
                    scopedMeetings: allScoped,
                    pinnedIDs: pinnedSnapshot,
                    limit: limitCount,
                    full: scopeMode == .full,
                    database: db)
            }
            guard !Task.isCancelled else { return }
            rankedMeetingsByExchange[exchangeID] = selected

            var prompt = MeetingAskService.buildLibraryPrompt(
                meetings: selected,
                excerptsByMeeting: excerpts,
                scopeTitle: scope,
                question: q,
                vocabulary: vocabulary,
                fast: useFast,
                transcriptScope: scopeMode,
                pinned: isPinnedQuery)
            if !prior.isEmpty {
                let hist = prior.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
                prompt += "\n\n## Previous Q&A in this thread\n\(hist)"
            }

            let flusher = startStreamFlushLoop(buffer: buffer) { delta in
                if let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) {
                    exchanges[idx].answer += delta
                }
            }
            defer { flusher.cancel() }

            do {
                let raw = try await LLMService.stream(
                    providerID: selectedProvider,
                    prompt: prompt,
                    fast: useFast,
                    model: chosenModel,
                    effort: chosenEffort,
                    speedTier: chosenSpeedTier,
                    timeout: timeout
                ) { buffer.append($0) }
                guard !Task.isCancelled else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let citations = CitationParser.extractLibraryCitations(from: trimmed, meetings: selected)
                let elapsed = Date.now.timeIntervalSince(startedAt)
                if let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) {
                    exchanges[idx].answer = trimmed
                    exchanges[idx].citations = citations
                    exchanges[idx].elapsedSeconds = elapsed
                    exchanges[idx].providerID = selectedProvider
                    exchanges[idx].isStreaming = false
                    let completed = exchanges[idx]
                    if let db {
                        _ = try? db.saveAskExchange(
                            threadID: threadID,
                            scopeKey: key,
                            meetingID: nil,
                            scopeTitle: scope,
                            exchange: completed,
                            providerID: selectedProvider)
                        threads = (try? db.fetchLibraryAskThreads(limit: AskHistory.limit)) ?? threads
                        app.noteAskHistoryChanged()
                    }
                }
                app.setAIProviderIssue(nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if let idx = exchanges.firstIndex(where: { $0.id == exchangeID }) {
                    exchanges[idx].error = MeetingProcessor.enhancementFailureMessage(
                        error, providerID: selectedProvider)
                    exchanges[idx].isStreaming = false
                }
            }
            startDate = nil
            askTask = nil
        }
    }
}

// MARK: - zertyn-ui Faithful Agent Subviews

private final class StreamChunkBuffer: Sendable {
    private let storage = Mutex("")
    func append(_ delta: String) { storage.withLock { $0 += delta } }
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

private func askProviderLabel(_ id: String) -> String {
    switch id {
    case "claude": "Claude"
    case "codex": "Codex"
    case "gemini": "Gemini"
    case "grok": "Grok"
    default: LLMProviders.spec(id: id)?.displayName ?? id
    }
}

private func askThinkingLabel(
    providerID: String,
    model: String?,
    effort: LLMReasoningEffort?,
    speedTier: LLMSpeedTier? = nil
) -> String {
    var parts = [askProviderLabel(providerID)]
    let cleanModel = AskPreferences.normalizedModel(model)
    if let cleanModel {
        parts.append(cleanModel)
    }
    if let effort, effort != .auto,
        LLMProviders.spec(id: providerID)?.supportedEfforts.contains(effort) == true
    {
        parts.append(effort.shortTitle)
    }
    if let speedTier, speedTier != .auto,
        LLMProviders.spec(id: providerID)?.supportedSpeedTiers(forModel: cleanModel).contains(speedTier) == true
    {
        parts.append(speedTier.shortTitle)
    }
    return "\(parts.joined(separator: " · ")) is reading the meeting…"
}

/// The saved conversations, and how their filter finds one.
enum AskHistory {
    /// Old conversations stay reachable: this only bounds what is read.
    static let limit = 2_000

    /// Looks in everything that was asked, not in the shortened title. Until
    /// the questions are read, the title stands in.
    static func matching(
        _ filter: String, in threads: [AskThread], questions: [String: [String]]
    ) -> [AskThread] {
        let text = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return threads }
        return threads.filter { thread in
            thread.scopeTitle.localizedStandardContains(text)
                || (questions[thread.id] ?? [thread.title]).contains { $0.localizedStandardContains(text) }
        }
    }
}

private struct AskHistoryRail: View {
    @Environment(AppState.self) private var app
    let threads: [AskThread]
    let activeThreadID: String
    let showScope: Bool
    let onNew: () -> Void
    let onSelect: (AskThread) -> Void
    let onDelete: (AskThread) -> Void
    @State private var filter = ""
    @State private var questions: [String: [String]] = [:]

    private var visibleThreads: [AskThread] {
        AskHistory.matching(filter, in: threads, questions: questions)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("History")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Text("\(threads.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                IconActionButton(
                    systemImage: "plus",
                    help: "New conversation",
                    size: 22,
                    iconSize: 10.5,
                    action: onNew)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)

            if threads.count > 5 {
                SearchFieldBar(placeholder: "Filter history", text: $filter, height: 26)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }

            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            if visibleThreads.isEmpty {
                Text(threads.isEmpty ? "No conversations yet" : "No matches")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visibleThreads) { thread in
                            AskHistoryRow(
                                thread: thread,
                                question: questions[thread.id]?.first ?? thread.title,
                                isActive: thread.id == activeThreadID,
                                showScope: showScope,
                                onSelect: { onSelect(thread) },
                                onDelete: { onDelete(thread) })
                        }
                    }
                    .padding(8)
                }
            }
        }
        .background(Theme.sidebarBg)
        .task(id: threads) {
            guard let db = app.database else { return }
            let ids = threads.map(\.id)
            let read = await TaskSupport.runDetached { try? db.fetchAskQuestions(threadIDs: ids) }
            if let read, !Task.isCancelled { questions = read }
        }
    }
}

private struct AskHistoryRow: View {
    let thread: AskThread
    let question: String
    let isActive: Bool
    let showScope: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(question)
                        .font(.system(size: 12, weight: isActive ? .medium : .regular))
                        .foregroundStyle(isActive ? Theme.textPrimary : Theme.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text(thread.updatedAt.formatted(.relative(presentation: .named)))
                            .lineLimit(1)
                        if showScope {
                            Text("·")
                            Text(thread.scopeTitle).lineLimit(1)
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
                }
                Spacer(minLength: 2)
                IconActionButton(
                    systemImage: "trash",
                    help: "Delete conversation",
                    size: 20,
                    iconSize: 9.5,
                    destructive: true,
                    action: onDelete
                )
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isActive
                    ? Color.white.opacity(0.08)
                    : (hovering ? Theme.cardHover : Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Centered empty prompt with uniform hairline-separated starter rows (no uneven card heights).
private struct AskStarterPanel: View {
    let title: String
    let subtitle: String
    let starters: [(icon: String, text: String)]
    let disabled: Bool
    let onPick: (String) -> Void

    var body: some View {
        // In a short window the icon goes first, before anything is pushed out.
        ViewThatFits(in: .vertical) {
            panel(compact: false)
            panel(compact: true)
        }
    }

    private func panel(compact: Bool) -> some View {
        VStack(spacing: compact ? 12 : 20) {
            VStack(spacing: compact ? 4 : 8) {
                if !compact {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Theme.accentLight)
                        .frame(width: 42, height: 42)
                        .background(Theme.accent.opacity(0.10), in: Circle())
                        .overlay(Circle().stroke(Theme.accent.opacity(0.26), lineWidth: 1))
                }
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(Theme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                ForEach(Array(starters.enumerated()), id: \.offset) { idx, item in
                    AskStarterRow(icon: item.icon, text: item.text, height: compact ? 34 : 42, disabled: disabled) {
                        onPick(item.text)
                    }
                    if idx < starters.count - 1 {
                        Rectangle()
                            .fill(Theme.borderSubtle)
                            .frame(height: 1)
                            .padding(.leading, 38)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radiusM, style: .continuous))
            .card(cornerRadius: Theme.radiusM)
        }
    }
}

private struct AskStarterRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let icon: String
    let text: String
    let height: CGFloat
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovering ? Theme.accentLight : Theme.textTertiary)
                    .frame(width: 18)
                Text(text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary.opacity(0.7))
                    .offset(x: hovering && !reduceMotion ? 1.5 : 0, y: hovering && !reduceMotion ? -1.5 : 0)
            }
            .padding(.horizontal, 14)
            .frame(height: height)
            .background(hovering ? Theme.cardHover : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .animation(reduceMotion ? nil : .easeOut(duration: Theme.motionFast), value: hovering)
        .onHover { hovering = $0 }
    }
}

/// Response card ported from `zertyn-ui/agentes/streaming-response` + `loading-state` + `citations`.
private struct AskExchangeCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let exchange: AskExchange
    let loadingLabel: String
    let startDate: Date?
    let renderedMarkdown: String
    let openAISettings: (() -> Void)?
    let onOpenCitationURL: (URL) -> OpenURLAction.Result
    let onTapCitation: (AskCitation) -> Void
    let onRegenerate: (() -> Void)?
    var saveToNotesTitle: String? = nil
    var onSaveToNotes: (() -> Void)? = nil
    var onExportMarkdown: (() -> Void)? = nil
    var extractedTasks: [ActionItem] = []
    var onAddTasks: (([ActionItem]) -> Void)? = nil
    @State private var sourcesOpen = false
    @State private var savedToNotes = false
    @State private var addedTasks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // User prompt pill — crisp right-aligned or elevated neutral bubble for effortless scan.
            HStack {
                Text(exchange.question)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(Theme.cardElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Theme.border, lineWidth: 1))
                    .textSelection(.enabled)
                Spacer(minLength: 40)
            }

            if let error = exchange.error {
                InlineNoticeBanner(
                    tone: .warning,
                    icon: "exclamationmark.triangle",
                    text: error,
                    actionTitle: openAISettings == nil ? nil : "AI Settings",
                    onAction: openAISettings)
            } else if exchange.isStreaming && exchange.answer.isEmpty {
                AgentLoadingState(
                    label: loadingLabel,
                    variant: .drive,
                    since: startDate,
                    tint: Theme.accentLight
                )
                .padding(.vertical, 6)
                .padding(.horizontal, 2)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    MarkdownBlocksView(blocks: MarkdownParser.parse(renderedMarkdown))
                        .environment(\.openURL, OpenURLAction(handler: onOpenCitationURL))

                    if exchange.isStreaming {
                        AgentLoadingState(
                            label: "Writing…",
                            variant: .dots,
                            since: startDate,
                            tint: Theme.accentLight
                        )
                        .padding(.top, 2)
                    } else {
                        // zertyn-ui StreamingResponse action bar + collapsible Sources disclosure.
                        // Who answered goes below when the row has no room for both.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) {
                                actions.fixedSize()
                                Spacer(minLength: 8)
                                meta
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) { actions.fixedSize() }
                                meta.padding(.leading, 7)
                            }
                        }
                        .padding(.top, 2)

                        if sourcesOpen && !exchange.citations.isEmpty {
                            VStack(spacing: 2) {
                                ForEach(Array(exchange.citations.enumerated()), id: \.element.id) { idx, citation in
                                    Button { onTapCitation(citation) } label: {
                                        HStack(spacing: 8) {
                                            Text("\(idx + 1)")
                                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                                .foregroundStyle(Theme.textSecondary)
                                                .frame(width: 18, height: 18)
                                                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                            Text(citation.label)
                                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                                .foregroundStyle(Theme.textPrimary.opacity(0.9))
                                                .lineLimit(1)
                                            Spacer()
                                            Image(systemName: citation.meetingID == nil ? "play.fill" : "arrow.up.right")
                                                .font(.system(size: citation.meetingID == nil ? 8 : 9.5, weight: .medium))
                                                .foregroundStyle(Theme.textTertiary)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .hoverHighlight(cornerRadius: 7)
                                }
                            }
                            .padding(5)
                            .background(Theme.surfaceCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Theme.border, lineWidth: 1))
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var metaFooter: String? {
        var parts: [String] = []
        if let pid = exchange.providerID { parts.append(askProviderLabel(pid)) }
        if let elapsed = exchange.elapsedSeconds { parts.append(ElapsedClockText.format(elapsed)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private var meta: some View {
        if let meta = metaFooter {
            Text(meta)
                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
    }

    @ViewBuilder private var actions: some View {
        StatefulCopyButton(help: "Copy response") {
            MeetingExporter.copyToPasteboard(exchange.answer, toast: "Answer copied")
        }
        if let onRegenerate {
            IconActionButton(
                systemImage: "arrow.clockwise",
                help: "Retry response",
                size: 24,
                iconSize: 10.5,
                action: onRegenerate)
        }
        if let onExportMarkdown {
            IconActionButton(
                systemImage: "arrow.down.doc",
                help: "Save as Markdown (.md)",
                size: 24,
                iconSize: 10.5,
                action: onExportMarkdown)
        }
        if let onSaveToNotes, let saveToNotesTitle {
            deliverableChip(
                title: savedToNotes ? "Saved" : saveToNotesTitle,
                icon: "note.text.badge.plus",
                done: savedToNotes,
                help: saveToNotesTitle
            ) {
                onSaveToNotes()
                savedToNotes = true
                Task {
                    try? await Task.sleep(for: .milliseconds(1800))
                    savedToNotes = false
                }
            }
        }
        if let onAddTasks, !extractedTasks.isEmpty {
            let count = extractedTasks.count
            let label = addedTasks
                ? "Added"
                : "+\(count) \(count == 1 ? "task" : "tasks")"
            deliverableChip(
                title: label,
                icon: "checklist",
                done: addedTasks,
                help: "Add the tasks in this answer to Tasks"
            ) {
                onAddTasks(extractedTasks)
                addedTasks = true
                Task {
                    try? await Task.sleep(for: .milliseconds(2200))
                    addedTasks = false
                }
            }
        }
        if !exchange.citations.isEmpty {
            Button {
                if reduceMotion { sourcesOpen.toggle() }
                else { withAnimation(Theme.springSwap) { sourcesOpen.toggle() } }
            } label: {
                HStack(spacing: 5) {
                    Text("\(exchange.citations.count) \(exchange.citations.count == 1 ? "source" : "sources")")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(sourcesOpen ? 180 : 0))
                }
                .foregroundStyle(sourcesOpen ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    sourcesOpen ? Theme.fillSubtle : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 6)
            .padding(.leading, 2)
        }
    }

    private func deliverableChip(
        title: String,
        icon: String,
        done: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: done ? "checkmark" : icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(done ? Theme.statusDone : Theme.textSecondary)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(done ? Theme.textPrimary : Theme.textSecondary)
            }
            .padding(.horizontal, 7.5)
            .frame(height: 24)
            .background(
                done ? Theme.statusDone.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 6)
        .help(help)
    }
}

/// Composer ported 1:1 from `zertyn-ui/agentes/prompt-input` (`rounded-2xl`, inline
/// provider selector, simple Fast/Full toggle OR optional manual Model/Effort/Part-Full
/// chips controlled by `Settings → AI`, animated circular `SendButton`).
private struct AskPromptComposer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let placeholder: String
    @Binding var draft: String
    @Binding var fastMode: Bool
    let manualControls: Bool
    @Binding var transcriptScope: AskTranscriptScope
    @Binding var providerID: String
    @Binding var selectedModel: String
    @Binding var selectedEffort: LLMReasoningEffort
    @Binding var selectedSpeedTier: LLMSpeedTier
    let availableModels: [String]
    let scopeHelp: String
    let isRunning: Bool
    let focus: FocusState<Bool>.Binding
    let onStop: () -> Void
    let onSubmit: () -> Void

    @State private var showingCustomModelPrompt = false
    @State private var customModelDraft = ""

    private var activeSpec: LLMProviderSpec? {
        LLMProviders.spec(id: providerID)
    }

    private var modelOptions: [String] {
        var list = availableModels.isEmpty ? (activeSpec?.defaultModelPresets ?? []) : availableModels
        if let active = AskPreferences.normalizedModel(selectedModel), !list.contains(active) {
            list.insert(active, at: 0)
        }
        return list
    }

    private var supportedEfforts: [LLMReasoningEffort] {
        activeSpec?.supportedEfforts ?? []
    }

    private var supportedSpeedTiers: [LLMSpeedTier] {
        activeSpec?.supportedSpeedTiers(forModel: selectedModel) ?? []
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isRunning
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .lineLimit(1...6)
                .foregroundStyle(Theme.textPrimary)
                .focused(focus)
                .onSubmit { onSubmit() }
                .disabled(isRunning)
                .padding(.horizontal, 6)
                .padding(.top, 4)

            HStack(spacing: 4) {
                providerMenu

                if manualControls {
                    modelMenu
                    if !supportedEfforts.isEmpty {
                        effortMenu
                    }
                    if !supportedSpeedTiers.isEmpty {
                        speedMenu
                    }
                    scopeMenu
                } else {
                    fastFullToggle
                }

                Spacer(minLength: 6)

                Button(action: isRunning ? onStop : onSubmit) {
                    Image(systemName: isRunning ? "stop.fill" : "arrow.up")
                        .font(.system(size: isRunning ? 10 : 12.5, weight: .semibold))
                        .foregroundStyle(isRunning ? Theme.textPrimary : (canSend ? .white : Theme.textTertiary))
                        .frame(width: 30, height: 30)
                        .background(
                            isRunning
                                ? Color.white.opacity(0.14)
                                : (canSend ? Theme.accent : Color.white.opacity(0.07)),
                            in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PressFadeButtonStyle())
                .disabled(!isRunning && !canSend)
                .help(isRunning ? "Stop" : canSend ? "Send (⏎)" : "Write a question first")
                .accessibilityLabel(isRunning ? "Stop" : "Send question")
            }
        }
        .padding(9)
        .background(Theme.surfaceCard, in: shape)
        .overlay(
            shape
                .stroke(focus.wrappedValue ? Theme.borderFocus : Theme.border, lineWidth: 1)
                .allowsHitTesting(false))
        .shadow(color: Color.black.opacity(0.22), radius: 12, y: 4)
        .animation(reduceMotion ? nil : Theme.springSwap, value: isRunning)
        .animation(reduceMotion ? nil : .easeOut(duration: Theme.motionFast), value: focus.wrappedValue)
        .alert("Custom model ID", isPresented: $showingCustomModelPrompt) {
            TextField("e.g. opus, gpt-6.2-sol, grok-4.7", text: $customModelDraft)
            Button("Use model") {
                selectedModel = AskPreferences.normalizedModel(customModelDraft) ?? ""
            }
            Button("Reset to default", role: .destructive) {
                selectedModel = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Passed directly to \(askProviderLabel(providerID)) for this chat.")
        }
    }

    private var providerMenu: some View {
        Menu {
            ForEach(LLMProviders.all) { spec in
                Button {
                    providerID = spec.id
                } label: {
                    if providerID == spec.id {
                        Label(askProviderLabel(spec.id), systemImage: "checkmark")
                    } else {
                        Text(askProviderLabel(spec.id))
                    }
                }
            }
        } label: {
            composerMenuChip(label: askProviderLabel(providerID), highlighted: false)
        }
        .neutralBorderlessMenu(tint: Theme.textSecondary)
        .hoverHighlight(cornerRadius: 8)
        .disabled(isRunning)
        .help("Choose which AI answers")
    }

    private var modelMenu: some View {
        let activeModel = AskPreferences.normalizedModel(selectedModel)
        return Menu {
            Button {
                selectedModel = ""
            } label: {
                if activeModel == nil {
                    Label("Default", systemImage: "checkmark")
                } else {
                    Text("Default")
                }
            }
            if !modelOptions.isEmpty {
                Divider()
                ForEach(modelOptions, id: \.self) { model in
                    Button {
                        selectedModel = model
                    } label: {
                        if activeModel == model {
                            Label(model, systemImage: "checkmark")
                        } else {
                            Text(model)
                        }
                    }
                }
            }
            Divider()
            Button("Custom model…") {
                customModelDraft = activeModel ?? ""
                showingCustomModelPrompt = true
            }
        } label: {
            composerMenuChip(
                label: compactModelLabel(activeModel ?? "Default"),
                highlighted: activeModel != nil)
        }
        .neutralBorderlessMenu(tint: activeModel != nil ? Theme.textPrimary : Theme.textSecondary)
        .hoverHighlight(cornerRadius: 8)
        .disabled(isRunning)
        .help(activeModel.map { "Model: \($0)" } ?? "Model: the default one")
    }

    private var effortMenu: some View {
        let active = selectedEffort != .auto
        return Menu {
            ForEach(supportedEfforts) { level in
                Button {
                    selectedEffort = level
                } label: {
                    if selectedEffort == level {
                        Label(level.title, systemImage: "checkmark")
                    } else {
                        Text(level.title)
                    }
                }
            }
        } label: {
            composerMenuChip(
                icon: "dial.medium",
                label: active ? selectedEffort.shortTitle : "Effort",
                highlighted: active)
        }
        .neutralBorderlessMenu(tint: active ? Theme.textPrimary : Theme.textSecondary)
        .hoverHighlight(cornerRadius: 8)
        .disabled(isRunning)
        .help("Reasoning effort: \(selectedEffort.title)")
    }

    private var speedMenu: some View {
        let active = selectedSpeedTier != .auto
        let isUltra = selectedSpeedTier == .ultrafast
        return Menu {
            ForEach(supportedSpeedTiers) { tier in
                Button {
                    selectedSpeedTier = tier
                } label: {
                    if selectedSpeedTier == tier {
                        Label(tier.title, systemImage: "checkmark")
                    } else {
                        Text(tier.title)
                    }
                }
            }
        } label: {
            composerMenuChip(
                icon: "bolt.fill",
                label: selectedSpeedTier.shortTitle,
                highlighted: active,
                accentTint: isUltra)
        }
        .neutralBorderlessMenu(tint: active ? Theme.textPrimary : Theme.textSecondary)
        .hoverHighlight(cornerRadius: 8)
        .disabled(isRunning)
        .help("Speed tier: \(selectedSpeedTier.title)")
    }

    private var scopeMenu: some View {
        let isFull = transcriptScope == .full
        return Menu {
            ForEach(AskTranscriptScope.allCases) { option in
                Button {
                    transcriptScope = option
                } label: {
                    if transcriptScope == option {
                        Label(option.menuTitle, systemImage: "checkmark")
                    } else {
                        Text(option.menuTitle)
                    }
                }
            }
        } label: {
            composerMenuChip(
                icon: isFull ? "doc.text" : "text.magnifyingglass",
                label: transcriptScope.title,
                highlighted: isFull,
                accentTint: isFull)
        }
        .neutralBorderlessMenu(tint: Theme.textSecondary)
        .hoverHighlight(cornerRadius: 8)
        .disabled(isRunning)
        .help(scopeHelp)
    }

    private var fastFullToggle: some View {
        Button {
            fastMode.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: fastMode ? "bolt.fill" : "doc.text")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(fastMode ? Theme.accentLight : Theme.textSecondary)
                Text(fastMode ? "Fast" : "Full")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                fastMode ? Theme.accent.opacity(0.08) : Color.white.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFadeButtonStyle())
        .hoverHighlight(cornerRadius: 8)
        .disabled(isRunning)
        .help(scopeHelp)
    }

    private func compactModelLabel(_ text: String, maxChars: Int = 22) -> String {
        guard text.count > maxChars else { return text }
        let head = (maxChars - 1) / 2
        let tail = maxChars - 1 - head
        return "\(text.prefix(head))…\(text.suffix(tail))"
    }

    private func composerMenuChip(
        icon: String? = nil,
        label: String,
        highlighted: Bool,
        accentTint: Bool = false
    ) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(accentTint ? Theme.accentLight : (highlighted ? Theme.textPrimary : Theme.textTertiary))
            }
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(highlighted ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            accentTint
                ? Theme.accent.opacity(0.08)
                : (highlighted ? Color.white.opacity(0.055) : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: true, vertical: true)
    }
}

private enum AskScroll { case end }

extension View {
    /// Keeps the end of the conversation in sight as it grows, also when an
    /// answer finishes and its row of actions appears under it.
    fileprivate func followsLastAnswer(_ exchanges: [AskExchange], _ proxy: ScrollViewProxy) -> some View {
        onChange(of: [exchanges.count, exchanges.last?.answer.count ?? 0, exchanges.last?.isStreaming == true ? 1 : 0]) {
            proxy.scrollTo(AskScroll.end, anchor: .bottom)
        }
    }
}
