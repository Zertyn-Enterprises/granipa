import SwiftUI

enum OverviewPreview {
    static func snippet(_ raw: String?, limit: Int = 320) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= limit { return trimmed }
        let end = trimmed.index(trimmed.startIndex, offsetBy: limit)
        var snippet = String(trimmed[..<end])
        if let lastSpace = snippet.lastIndex(of: " "), lastSpace > snippet.startIndex {
            snippet = String(snippet[..<lastSpace])
        }
        return snippet.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

/// Observable overview chrome: full-screen progress only when nothing
/// readable exists; otherwise keep summary/notes/actions mounted.
enum OverviewPresentation {
    enum Busy: Equatable {
        case enhancing
        case processing

        var title: String {
            switch self {
            case .enhancing: "Writing notes…"
            case .processing: "Processing this recording…"
            }
        }

        /// What leaves the Mac, and who gets it, said before and while it happens.
        func detail(provider: String) -> String {
            switch self {
            case .processing:
                "After transcribing, \(provider) gets the text and your notes, never the audio, and writes the summary and the tasks."
            case .enhancing:
                "\(provider) gets the transcript and your notes, never the audio. The summary and the tasks appear here."
            }
        }
    }

    enum Layout: Equatable {
        case fullProgress(Busy)
        case content(progress: Busy?)
    }

    static func busy(isEnhancing: Bool, isProcessing: Bool) -> Busy? {
        if isEnhancing { return .enhancing }
        if isProcessing { return .processing }
        return nil
    }

    static func hasReadableContent(
        summary: String?,
        notesMarkdown: String?,
        enhancedNotesMarkdown: String?,
        actionItemsJSON: String?
    ) -> Bool {
        OverviewPreview.snippet(summary) != nil
            || OverviewPreview.snippet(notesMarkdown) != nil
            || OverviewPreview.snippet(enhancedNotesMarkdown) != nil
            || !ActionItem.decodeList(from: actionItemsJSON).isEmpty
    }

    static func layout(
        isEnhancing: Bool,
        isProcessing: Bool,
        hasReadableContent: Bool
    ) -> Layout {
        guard let busy = busy(isEnhancing: isEnhancing, isProcessing: isProcessing) else {
            return .content(progress: nil)
        }
        if hasReadableContent {
            return .content(progress: busy)
        }
        return .fullProgress(busy)
    }

    static func enhanceDisabledReason(
        isEnhancing: Bool,
        isProcessing: Bool,
        isRecordingThisMeeting: Bool,
        hasText: Bool = true
    ) -> String? {
        if isRecordingThisMeeting { return "Available once the recording stops." }
        if isEnhancing { return "Notes are being written." }
        if isProcessing { return "Available once processing finishes — it writes the notes itself." }
        if !hasText { return "There is no transcript and nothing in My notes to write from." }
        return nil
    }

    /// What a meeting without notes needs before they can be written.
    static func missingNotesMessage(
        hasTranscript: Bool, hasNotes: Bool, hasAudio: Bool, audioUsable: Bool = true
    ) -> String {
        if hasTranscript { return "This meeting has no summary yet. Write it now from the transcript." }
        if hasNotes { return "Grañipa can summarize what you wrote in My notes." }
        return noTextMessage(hasAudio: hasAudio, audioUsable: audioUsable)
            ?? "Record the meeting or write something in My notes first. Then Grañipa can summarize it."
    }

    /// A recording without text: what to do next. Nil when nothing was recorded.
    static func noTextMessage(hasAudio: Bool, audioUsable: Bool) -> String? {
        guard hasAudio else { return nil }
        return audioUsable
            ? "This recording has no text. If someone spoke in it, transcribe it again in Transcript, or write something in My notes first."
            : "This recording has no audio that can be transcribed. Write something in My notes first."
    }
}

enum TranscriptSource {
    static func label(_ channel: AudioChannel) -> String {
        switch channel {
        case .mic: "Mic"
        case .system: "System"
        }
    }
}

enum TranscriptLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

@MainActor
@Observable
final class MeetingTranscriptModel {
    private(set) var segments: [TranscriptSegment] = []
    private(set) var phase: TranscriptLoadPhase = .idle
    private var loadID = 0

    func reload(_ fetch: @escaping @Sendable () async throws -> [TranscriptSegment]) {
        loadID += 1
        let current = loadID
        phase = .loading
        Task {
            do {
                let loaded = try await fetch()
                guard current == loadID else { return }
                segments = loaded
                phase = .loaded
            } catch {
                guard current == loadID else { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

struct MeetingActionItemsView: View {
    @Environment(AppState.self) private var app
    let meeting: Meeting

    @State private var draft: TaskDraft?

    var body: some View {
        let catalog = app.taskCatalog
        let rows = catalog.entries.filter { $0.meetingID == meeting.id }
        let done = rows.count - catalog.openCounts[meeting.id, default: 0]
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                if !rows.isEmpty {
                    Text("\(done) of \(rows.count) completed")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                    ThinProgressBar(
                        progress: Double(done) / Double(rows.count),
                        tint: done == rows.count ? Theme.statusDone : Theme.accent,
                        height: 3)
                        .frame(maxWidth: 120)
                }
                Spacer()
                Button { draft = TaskDraft(meetingID: meeting.id) } label: {
                    Label("Add task", systemImage: "plus")
                }
                .granipaSecondaryControl()
                .disabled(catalog.unreadable.contains(meeting.id))
            }
            if rows.isEmpty {
                EmptyStateView(
                    icon: "checklist",
                    title: catalog.unreadable.contains(meeting.id) ? "Couldn’t load tasks" : "No tasks yet",
                    message: catalog.unreadable.contains(meeting.id)
                        ? "The original list has been preserved."
                        : "Add a task here to track it in Tasks alongside your other commitments.")
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { entry in
                            TaskLine(id: entry.id, today: TaskDay(.now), showSource: false,
                                     edit: { draft = TaskDraft(entry: $0) })
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .frame(maxWidth: Theme.maxReadingColumnWidth, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(Theme.canvasBg)
        .sheet(item: $draft) { TaskEditor(draft: $0) }
    }
}

/// Whom a new name reaches. Settled when the alert opens, so that renaming
/// does what the alert says.
struct SpeakerRename: Equatable {
    let line: TranscriptSegment
    /// Once the call has any voice told apart or named, the lines left without
    /// a name may be different people's: naming one says nothing of the rest.
    let onlyThisLine: Bool

    init(_ line: TranscriptSegment, in segments: [TranscriptSegment]) {
        self.line = line
        onlyThisLine = line.speaker == DiarizationService.unnamedSpeaker && Self.hasVoicesApart(segments)
    }

    static func hasVoicesApart(_ segments: [TranscriptSegment]) -> Bool {
        segments.contains { $0.channel == .system && $0.speaker != DiarizationService.unnamedSpeaker }
    }

    var scope: String {
        onlyThisLine
            ? "Applies only to this line. The other lines without a name may be someone else’s."
            : "Applies to every line by this speaker in the meeting."
    }

    /// Processing includes time in the queue and, after the last rewrite,
    /// writing notes and organizing the meeting.
    static func canRename(status: MeetingStatus, stage: MeetingProcessor.Stage?) -> Bool {
        switch stage {
        case .transcribingAudio, .transcribingCall, .identifyingSpeakers: false
        case .writingNotes, .organizing: status != .recording
        case nil: status == .ready
        }
    }

    /// Recheck at confirmation: transcription may have started with the alert
    /// open. Nil means the edit was blocked, true means a voice was remembered.
    func apply(_ name: String, in database: AppDatabase, stage: MeetingProcessor.Stage? = nil) throws -> Bool? {
        guard let meeting = try database.fetchMeeting(id: line.meetingID),
            Self.canRename(status: meeting.status, stage: stage)
        else { return nil }
        return try database.renameSpeakerAndEnrollVoiceprint(
            meetingID: line.meetingID, from: line.speaker, to: name,
            onlyLineID: onlyThisLine ? line.id : nil)
    }
}

struct MeetingTranscriptView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct AnalysisKey: Equatable {
        let segments: [TranscriptSegment]
        let language: String
        let candidates: [String]
        let canCheckLanguage: Bool
    }

    let segments: [TranscriptSegment]
    let loadPhase: TranscriptLoadPhase
    let live: TranscriptionCoordinator?
    let isProcessing: Bool
    let processingTitle: String
    var processingProgress: Double? = nil
    var meetingLanguage: String = "auto"
    var candidateLocales: [String] = LanguageDetection.defaultProbeLocales
    @Bindable var playback: MeetingPlaybackController
    @Binding var autoscroll: Bool
    @Binding var selectedID: String?
    @Binding var search: String
    @Binding var speakerFilter: String?
    @Binding var scrollToSegmentID: String?
    var jumpHighlightQuery: String = ""
    let onRename: ((TranscriptSegment) -> Void)?
    var audioUsable = true
    let onRetry: () -> Void
    /// Set when the saved audio can be transcribed again.
    let onTranscribeAgain: (() -> Void)?
    /// Set when the saved audio can be transcribed again in a specific locale.
    var onTranscribeAgainWithLanguage: ((String) -> Void)? = nil

    @FocusState private var searchFocused: Bool
    @State private var talkReport: SpeakerTalkTime.Report?
    @State private var suggestedLocale: String?
    @State private var dismissedMismatchLocale: String?
    @State private var rowsCache = TranscriptRowsCache()
    @State private var currentIDs: Set<String> = []
    @State private var pendingStart: TranscriptPendingStart?

    private var shown: [TranscriptSegment] {
        live.map(\.liveSegments) ?? segments
    }

    private var canPlay: Bool {
        switch playback.state {
        case .ready, .playing, .paused, .ended: true
        case .idle, .preparing, .failed: false
        }
    }

    var body: some View {
        Group {
            if let live, shown.isEmpty, case .failed(let message) = live.phase {
                failed(message: message, retry: { live.retryIfFailed() })
            } else if live == nil, shown.isEmpty, case .failed(let message) = loadPhase {
                loadFailed(message: message)
            } else if shown.isEmpty, live == nil, loadPhase == .loading || loadPhase == .idle {
                TranscriptSkeletonView()
            } else if shown.isEmpty, live == nil, isProcessing {
                CenteredProcessingProgress(
                    title: processingTitle,
                    detail: "The transcript and AI notes appear when processing finishes.",
                    progress: processingProgress)
            } else if shown.isEmpty && live == nil {
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: "text.quote",
                        title: "No transcript yet",
                        message: !audioUsable
                            ? "This recording has no audio that can be transcribed."
                            : onTranscribeAgain == nil
                            ? "Record this meeting and everything said appears here, with who said it."
                            : "The audio of this recording is saved, so it can be transcribed now.")
                    if let onTranscribeAgain {
                        Button("Transcribe", action: onTranscribeAgain)
                            .font(.system(size: 13, weight: .medium))
                            .granipaSecondaryControl()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                populated
            }
        }
        .background(Theme.canvasBg)
        .task(id: AnalysisKey(
            segments: shown, language: meetingLanguage, candidates: candidateLocales,
            canCheckLanguage: live == nil && onTranscribeAgainWithLanguage != nil)
        ) {
            let source = shown
            let lang = meetingLanguage
            let candidates = candidateLocales
            let checkMismatch = live == nil && onTranscribeAgainWithLanguage != nil && lang != "auto"
            let (report, mismatch) = await Task.detached(priority: .utility) { () -> (SpeakerTalkTime.Report, String?) in
                let report = SpeakerTalkTime.report(segments: source)
                var detected: String?
                if checkMismatch {
                    var sample = ""
                    sample.reserveCapacity(2_400)
                    for seg in source where seg.isFinal {
                        if !sample.isEmpty { sample.append(" ") }
                        sample.append(seg.text)
                        if sample.count >= 2_400 { break }
                    }
                    detected = LanguageDetection.detectedMismatchLocale(
                        transcriptSample: sample,
                        chosenLocale: lang,
                        candidates: candidates)
                }
                return (report, detected)
            }.value
            guard !Task.isCancelled else { return }
            talkReport = report
            suggestedLocale = mismatch
        }
    }

    private var populated: some View {
        let (timeline, displayRows, speakerNames) = rowsCache.rows(
            for: shown, query: search, speaker: speakerFilter)
        let rows = timeline.rows
        let activeHighlight = search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? jumpHighlightQuery : search

        return VStack(spacing: 0) {
            toolbar(speakers: speakerNames)
            Rectangle().fill(Theme.borderSubtle).frame(height: 1)

            if let suggested = suggestedLocale,
                suggested != dismissedMismatchLocale,
                let onRetranscribe = onTranscribeAgainWithLanguage,
                live == nil, !isProcessing
            {
                mismatchBanner(suggested: suggested, onRetranscribe: onRetranscribe)
                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(displayRows) { entry in
                            let segment = entry.segment
                            let rename = onRename.map { action in { action(segment) } }
                            SegmentRow(
                                segment: segment,
                                isCurrent: currentIDs.contains(segment.id),
                                isSelected: selectedID == segment.id,
                                isContinuation: entry.isContinuation,
                                highlightQuery: activeHighlight,
                                playback: live == nil ? playback : nil,
                                onPlay: canPlay ? { start(segment, play: true) } : nil,
                                onSelect: { start(segment, play: false) },
                                onSeekToSeconds: (live == nil && canPlay)
                                    ? { secs in start(segment, at: secs, play: true) }
                                    : nil,
                                onRenameSpeaker: rename
                            )
                            .id(segment.id)
                            .contextMenu {
                                if let rename {
                                    Button("Rename \"\(segment.speaker)\"…", action: rename)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .overlay {
                    if rows.isEmpty && !shown.isEmpty {
                        errorState(
                            icon: "magnifyingglass", title: "No matching lines",
                            message: "Try a different phrase or include all speakers.",
                            button: "Clear filters"
                        ) {
                            search = ""
                            speakerFilter = nil
                        }
                    }
                }
                .onAppear {
                    if let target = scrollToSegmentID, rows.contains(where: { $0.id == target }) {
                        proxy.scrollTo(target, anchor: .center)
                        scrollToSegmentID = nil
                    }
                }
                .onChange(of: scrollToSegmentID) { _, target in
                    guard let target, rows.contains(where: { $0.id == target }) else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: Theme.motionNormal)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                    scrollToSegmentID = nil
                }
                .onChange(of: rows.count) {
                    if let target = scrollToSegmentID, rows.contains(where: { $0.id == target }) {
                        proxy.scrollTo(target, anchor: .center)
                        scrollToSegmentID = nil
                        return
                    }
                    guard autoscroll, let last = rows.last else { return }
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
                .onChange(of: currentIDs) {
                    guard autoscroll,
                        let id = rows.first(where: { currentIDs.contains($0.id) })?.id
                    else { return }
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            footer(matching: rows.count)
        }
        .background {
            Button("Search transcript") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
                .accessibilityHidden(true)
            TranscriptPlaybackCursor(playback: playback, timeline: timeline, currentIDs: $currentIDs)
        }
        // loadedURLs always changes once the other source's files are open,
        // even when the preparing state never reaches a render.
        .onChange(of: playback.loadedURLs) {
            guard let pending = pendingStart else { return }
            pendingStart = nil
            guard playback.state == .ready else { return }
            playback.seek(to: pending.seconds)
            if pending.play { playback.play() }
        }
        .onChange(of: playback.state) { _, state in
            if case .failed = state { pendingStart = nil }
        }
    }

    private func mismatchBanner(
        suggested: String,
        onRetranscribe: @escaping (String) -> Void
    ) -> some View {
        let suggestedName = LanguageDetection.displayName(suggested)
        let currentName = InspectorFormat.languageLabel(forIdentifier: meetingLanguage)
        return HStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.statusFailed)
            Text("This looks like \(suggestedName), but was transcribed in \(currentName).")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textPrimary.opacity(0.9))
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Re-transcribe in \(suggestedName)…") {
                onRetranscribe(suggested)
            }
            .font(.system(size: 12, weight: .semibold))
            .granipaPrimaryControl()
            IconActionButton(
                systemImage: "xmark",
                help: "Dismiss language notice",
                size: 22,
                iconSize: 10
            ) {
                dismissedMismatchLocale = suggested
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 9)
        .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(Theme.statusFailed.opacity(0.08))
    }

    /// Plays or cues a line (or an exact word timestamp inside it) from its own
    /// channel's file (or both together).
    private func start(_ segment: TranscriptSegment, at customSeconds: Double? = nil, play: Bool) {
        selectedID = segment.id
        guard canPlay else { return }
        let targetSeconds = customSeconds ?? segment.startSeconds
        let own: PlaybackSource = segment.channel == .mic ? .mic : .system
        if playback.source != .both, playback.source != own,
            playback.availableSources.contains(own)
        {
            pendingStart = TranscriptPendingStart(seconds: targetSeconds, play: play)
            playback.selectSource(own)
            return
        }
        playback.seek(to: targetSeconds)
        if play { playback.play() }
    }

    private func toolbar(speakers: [String]) -> some View {
        HStack(spacing: 8) {
            SearchFieldBar(
                placeholder: "Search transcript",
                text: $search,
                focus: $searchFocused)
            speakerMenu(speakers: speakers)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 9)
        .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func speakerMenu(speakers: [String]) -> some View {
        Menu {
            Picker("Speakers", selection: $speakerFilter) {
                Text("All speakers").tag(String?.none)
                ForEach(speakers, id: \.self) { name in
                    Text(name).tag(String?.some(name))
                }
            }
            .pickerStyle(.inline)
        } label: {
            DropdownMenuChip(
                title: speakerFilter ?? "All speakers",
                icon: "person.2",
                active: speakerFilter != nil)
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .disabled(speakers.isEmpty)
        .accessibilityLabel("Filter speakers")
        .help("Filter speakers")
    }

    private func footer(matching count: Int) -> some View {
        HStack(spacing: 10) {
            Text(resultLabel(matching: count))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)

            if let summary = compactSpeakerSummary {
                Text("·")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                Text(summary)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 12)

            Toggle("Auto-scroll", isOn: $autoscroll)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityLabel("Auto-scroll")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 8)
        .frame(maxWidth: Theme.maxReadingColumnWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .overlay(alignment: .top) { Rectangle().fill(Theme.borderSubtle).frame(height: 1) }
    }

    private var compactSpeakerSummary: String? {
        guard let rows = talkReport?.rows, !rows.isEmpty else { return nil }
        return rows.prefix(3).map { row in
            let pct = row.share.isFinite ? Int((max(0, row.share) * 100).rounded()) : 0
            return "\(row.speaker) \(pct)%"
        }.joined(separator: " · ")
    }

    private func resultLabel(matching count: Int) -> String {
        let needle = TranscriptQuery.normalizedQuery(search)
        if needle.isEmpty, speakerFilter == nil {
            return "\(count) lines"
        }
        return count == 1 ? "1 result" : "\(count) results"
    }

    private func failed(message: String, retry: @escaping () -> Void) -> some View {
        errorState(icon: "xmark.circle", title: "Transcription failed", message: message, button: "Retry", action: retry)
    }

    private func loadFailed(message: String) -> some View {
        errorState(icon: "exclamationmark.triangle", title: "Couldn't load the transcript", message: message, button: "Try Again", action: onRetry)
    }

    private func errorState(
        icon: String, title: String, message: String, button: String, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 12) {
            EmptyStateView(icon: icon, title: title, message: message)
            Button(button, action: action)
                .font(.system(size: 12.5, weight: .medium))
                .granipaSecondaryControl()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CenteredProcessingProgress: View {
    let title: String
    let detail: String
    let progress: Double?
    var startedAt: Date? = nil
    var onCancel: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            if let progress {
                VStack(spacing: 9) {
                    AgentLoadingState(
                        label: progress > 0 ? "\(title) \(Int((progress * 100).rounded()))%" : title,
                        variant: .drive,
                        since: startedAt,
                        tint: Theme.accentLight)
                    ThinProgressBar(progress: progress, trackColor: Color.white.opacity(0.08), height: 3)
                        .frame(width: 240)
                }
            } else {
                AgentLoadingState(
                    label: title,
                    variant: .orbit,
                    since: startedAt,
                    tint: Theme.accentLight)
            }
            Text(detail)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textTertiary)
            if let onCancel {
                Button("Stop", action: onCancel)
                    .font(.system(size: 12, weight: .medium))
                    .granipaSecondaryControl()
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
