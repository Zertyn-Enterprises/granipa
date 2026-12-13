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

        var detail: String {
            "The overview fills in when processing finishes."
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
        isRecordingThisMeeting: Bool
    ) -> String? {
        if isRecordingThisMeeting { return "Available once the recording stops." }
        if isEnhancing { return "Notes are being written." }
        if isProcessing { return "Available once processing finishes — it writes the notes itself." }
        return nil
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

struct MeetingOverviewView: View {
    @Environment(AppState.self) private var app
    @Environment(\.openAISettings) private var openAISettings
    let meeting: Meeting
    let isProcessing: Bool
    let onOpenNotes: () -> Void
    let onOpenEnhanced: () -> Void
    let onOpenActionItems: () -> Void
    var onBeforeEnhance: (() -> Void)? = nil

    private var isEnhancing: Bool {
        app.enhancingMeetingIDs.contains(meeting.id)
    }

    var body: some View {
        let items = ActionItem.decodeList(from: meeting.actionItemsJSON)
        let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let notesSnippet = OverviewPreview.snippet(meeting.notesMarkdown)
        let enhancedSnippet = OverviewPreview.snippet(meeting.enhancedNotesMarkdown)
        let hasAudio = meeting.audioMicPath != nil || meeting.audioSystemPath != nil
        let hasReadable =
            !summary.isEmpty || notesSnippet != nil || enhancedSnippet != nil || !items.isEmpty
        let isBare = !hasAudio && !hasReadable

        switch OverviewPresentation.layout(
            isEnhancing: isEnhancing,
            isProcessing: isProcessing,
            hasReadableContent: hasReadable
        ) {
        case .fullProgress(let busy):
            fullProgress(busy)
        case .content(let progress):
            populated(
                progress: progress,
                summary: summary,
                items: items,
                notesSnippet: notesSnippet,
                enhancedSnippet: enhancedSnippet,
                isBare: isBare)
        }
    }

    private func title(_ busy: OverviewPresentation.Busy) -> String {
        switch busy {
        case .processing:
            app.processingStage(for: meeting.id)?.title ?? busy.title
        case .enhancing:
            "Writing notes with \(app.activeEnhanceLabel(for: meeting.id))…"
        }
    }

    private func fullProgress(_ busy: OverviewPresentation.Busy) -> some View {
        CenteredProcessingProgress(
            title: title(busy),
            detail: busy.detail,
            progress: busy == .processing ? app.processingProgress(for: meeting.id) : nil,
            startedAt: app.workStartedAt(for: meeting.id),
            onCancel: isEnhancing ? { app.cancelEnhancement(meetingID: meeting.id) } : nil)
    }

    private func populated(
        progress: OverviewPresentation.Busy?,
        summary: String,
        items: [ActionItem],
        notesSnippet: String?,
        enhancedSnippet: String?,
        isBare: Bool
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let progress {
                    compactProgress(progress)
                }
                if let error = app.enhancementError(for: meeting.id) {
                    enhancementErrorBanner(error)
                }
                summaryCard(summary: summary)
                secondaryCards(
                    items: items,
                    notesSnippet: notesSnippet,
                    enhancedSnippet: enhancedSnippet)
                if isBare {
                    Button("Open notes", action: onOpenNotes)
                        .font(.system(size: 13, weight: .medium))
                        .granipaSecondaryControl()
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: Theme.maxReadableWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Theme.canvasBg)
    }

    private func enhancementErrorBanner(_ message: String) -> some View {
        InlineNoticeBanner(
            tone: .warning,
            icon: "exclamationmark.triangle",
            text: message,
            actionTitle: openAISettings == nil ? nil : "Open AI Settings",
            onAction: openAISettings)
    }

    private func compactProgress(_ busy: OverviewPresentation.Busy) -> some View {
        let fraction = busy == .processing ? app.processingProgress(for: meeting.id) : nil
        let started = app.workStartedAt(for: meeting.id)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 9) {
                PixelGridLoader(variant: .drive, cellSize: 3, gap: 1.2, color: Theme.accentLight)
                ThinkingShimmer(text: title(busy), fontSize: 12.5)
                Spacer(minLength: 0)
                if let fraction, fraction > 0 {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 11.5, design: .monospaced).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                } else if let started {
                    ElapsedClockText(since: started)
                }
                if isEnhancing {
                    Button("Cancel") { app.cancelEnhancement(meetingID: meeting.id) }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .buttonStyle(.plain)
                        .hoverHighlight(cornerRadius: 5)
                }
            }
            if let fraction {
                ThinProgressBar(progress: fraction, trackColor: Color.white.opacity(0.07), height: 2.5)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .card(cornerRadius: Theme.radiusS)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title(busy))
    }

    @ViewBuilder
    private func secondaryCards(
        items: [ActionItem],
        notesSnippet: String?,
        enhancedSnippet: String?
    ) -> some View {
        let actions = !items.isEmpty
        let notes = notesSnippet != nil || enhancedSnippet != nil
        if actions || notes {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    if actions { actionCard(items: items).frame(minWidth: 280) }
                    if notes {
                        notesColumn(notesSnippet: notesSnippet, enhancedSnippet: enhancedSnippet)
                            .frame(minWidth: 280)
                    }
                }
                VStack(alignment: .leading, spacing: 16) {
                    if actions { actionCard(items: items) }
                    if notes {
                        notesColumn(notesSnippet: notesSnippet, enhancedSnippet: enhancedSnippet)
                    }
                }
            }
        }
    }

    private func notesColumn(notesSnippet: String?, enhancedSnippet: String?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let snippet = notesSnippet {
                previewCard(
                    title: "Notes",
                    snippet: snippet,
                    actionTitle: "Open",
                    action: onOpenNotes)
            }
            if let snippet = enhancedSnippet {
                previewCard(
                    title: "AI notes",
                    snippet: snippet,
                    actionTitle: "View",
                    action: onOpenEnhanced)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryCard(summary: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("Summary")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if !summary.isEmpty {
                    StatefulCopyButton(help: "Copy summary", iconSize: 11.5, size: 26) {
                        MeetingExporter.copyToPasteboard(summary, toast: "Summary copied")
                    }
                }
                enhanceButton(
                    title: summary.isEmpty ? "Enhance now" : "Re-enhance",
                    primary: summary.isEmpty)
            }
            if summary.isEmpty {
                Text("No summary yet. Generate a summary, structured notes, and action items from the transcript.")
                    .font(.system(size: 13.5))
                    .lineSpacing(3.5)
                    .foregroundStyle(Theme.textTertiary)
            } else {
                MarkdownText(markdown: summary)
                    .font(.system(size: 14))
                    .lineSpacing(5.5)
                    .foregroundStyle(Theme.textPrimary.opacity(0.88))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(cornerRadius: Theme.radiusM)
    }

    private func actionCard(items: [ActionItem]) -> some View {
        let doneCount = items.count { $0.done == true }
        let ratio = CGFloat(doneCount) / CGFloat(max(items.count, 1))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Action items")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(doneCount > 0 ? "\(doneCount)/\(items.count)" : "\(items.count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button("View all", action: onOpenActionItems)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .buttonStyle(.plain)
                    .accessibilityLabel("View all action items")
            }
            ThinProgressBar(
                progress: Double(ratio),
                tint: doneCount == items.count ? Theme.statusDone : Theme.accent,
                height: 2.5)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(items.indices, id: \.self) { index in
                    ActionItemRow(item: items[index]) {
                        app.toggleActionItem(meetingID: meeting.id, index: index)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(cornerRadius: Theme.radiusM)
    }

    private func previewCard(
        title: String,
        snippet: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button(actionTitle, action: action)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .buttonStyle(.plain)
            }
            Text(snippet)
                .font(.system(size: 13))
                .lineSpacing(4)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(cornerRadius: Theme.radiusM)
    }

    @ViewBuilder
    private func enhanceButton(title: String, primary: Bool) -> some View {
        let blocked = OverviewPresentation.enhanceDisabledReason(
            isEnhancing: isEnhancing,
            isProcessing: isProcessing,
            isRecordingThisMeeting: app.recorder.meetingID == meeting.id)
        let button = Button {
            onBeforeEnhance?()
            Task { await app.enhanceNow(meetingID: meeting.id) }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: primary ? .semibold : .medium))
        }
        .disabled(blocked != nil)
        .help(blocked ?? "Write the summary and notes from the transcript and your notes")
        .accessibilityLabel(title == "Re-enhance" ? "Regenerate summary" : "Enhance now")

        if primary {
            button.granipaPrimaryControl()
        } else {
            button.granipaSecondaryControl()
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
    let processingStage: MeetingProcessor.Stage?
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
    let onRename: (String) -> Void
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
                    title: processingStage?.title ?? "Processing this recording…",
                    detail: "The transcript and AI notes appear when processing finishes.",
                    progress: processingProgress)
            } else if shown.isEmpty && live == nil {
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: "text.quote",
                        title: "No transcript",
                        message: onTranscribeAgain == nil
                            ? "The transcript will appear here once a recording exists."
                            : "The audio of this recording is saved, so it can be transcribed again.")
                    if let onTranscribeAgain {
                        Button("Transcribe again", action: onTranscribeAgain)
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
                                onRenameSpeaker: live == nil
                                    ? { onRename(segment.speaker) } : nil
                            )
                            .id(segment.id)
                            .contextMenu {
                                if live == nil {
                                    Button("Rename \"\(segment.speaker)\"…") {
                                        onRename(segment.speaker)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
            Button("Re-transcribe in \(suggestedName)") {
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
        .frame(maxWidth: .infinity, alignment: .leading)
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

private struct CenteredProcessingProgress: View {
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
