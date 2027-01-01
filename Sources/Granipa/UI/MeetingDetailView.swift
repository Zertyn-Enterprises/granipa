import SwiftUI

enum MeetingHeaderMeta {
    struct Item: Equatable {
        var text: String
        var systemImage: String
    }

    static func items(
        createdAt: Date,
        startedAt: Date?,
        endedAt: Date?,
        language: String,
        folderName: String?,
        phase: MeetingPipelinePhase,
        hasAudio: Bool
    ) -> [Item] {
        var result: [Item] = [
            Item(
                text: dateText(createdAt: createdAt, startedAt: startedAt, endedAt: endedAt),
                systemImage: "calendar")
        ]
        if let duration = MeetingLibrary.durationLabel(from: startedAt, to: endedAt) {
            result.append(Item(text: duration, systemImage: "clock"))
        }
        if language != "auto" {
            result.append(
                Item(
                    text: String(language.prefix(2)).uppercased(),
                    systemImage: "globe"))
        }
        if let folderName, !folderName.isEmpty {
            result.append(Item(text: folderName, systemImage: "folder"))
        }
        if phase.isLive {
            result.append(Item(text: phase.label, systemImage: phase.systemImage))
        } else if hasAudio {
            result.append(Item(text: "Recorded", systemImage: "checkmark.circle.fill"))
        }
        return result
    }

    static func dateText(createdAt: Date, startedAt: Date?, endedAt: Date?) -> String {
        if let startedAt, let endedAt {
            let day = startedAt.formatted(.dateTime.month(.abbreviated).day().year())
            let from = startedAt.formatted(.dateTime.hour().minute())
            let to = endedAt.formatted(.dateTime.hour().minute())
            return "\(day) · \(from) – \(to)"
        }
        let start = startedAt ?? createdAt
        return start.formatted(.dateTime.weekday(.wide).month().day().hour().minute())
    }
}

struct MeetingDetailView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("probeLocales") private var probeLocalesRaw = "en-US,es-ES"
    /// Editor copy; `baseline` is the stored meeting it was last synced to,
    /// so a save writes only what the user changed since.
    @State private var meeting: Meeting
    @State private var baseline: Meeting
    @State private var tab: Tab
    @State private var transcript = MeetingTranscriptModel()
    @State private var requestedTranscript: String?
    @State private var enhancedDocument = EnhancedNotesDocument()
    @State private var saveTask: Task<Void, Never>?
    @State private var hasPendingSave = false
    @State private var saveFailed = false
    @State private var showOrganizer = false
    @State private var taskDraft: TaskDraft?
    @State private var notesPreview = false
    /// Whether some track can be transcribed. Nil while it is being checked.
    @State private var audioUsable: Bool?
    @State private var missingAudio: String?
    @State private var canRecord = false
    @State private var renaming: SpeakerRename?
    @State private var askMessageCount = 0
    @State private var renameSpeakerTo = ""
    @State private var playback = MeetingPlaybackController()
    @State private var autoscroll = false
    @State private var selectedSegmentID: String?
    @State private var scrollToSegmentID: String?
    @State private var deferredJump: TranscriptJump?
    /// Typed on Summary, asked as soon as the Ask tab is ready.
    @State private var pendingQuestion: String?
    @State private var pendingSeek: Double?
    @State private var jumpHighlightQuery = ""
    @State private var transcriptSearch = ""
    @State private var speakerFilter: String?
    @State private var deletingMeetingID: String?
    @State private var confirmTranscribeAgain = false
    @State private var pendingRetranscribeLocale: String?
    @FocusState private var notesFocused: Bool
    @State private var quickNoteScrolls = 0

    private static let commonLocales = [
        "en-US", "es-ES", "fr-FR", "de-DE", "pt-BR", "it-IT", "nl-NL", "ja-JP", "ko-KR", "zh-CN",
    ]

    private var isEnhancing: Bool {
        app.enhancingMeetingIDs.contains(meeting.id)
    }

    private var isLiveStage: Bool {
        app.recorder.isBusy && app.recorder.meetingID == meeting.id
    }

    private var freshMeeting: Meeting {
        app.meetings.first { $0.id == meeting.id } ?? meeting
    }

    private var configuredLanguageChoices: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for id in LanguageDetection.parseProbeLocales(probeLocalesRaw) {
            if seen.insert(id).inserted { result.append(id) }
        }
        return result
    }

    private var secondaryLanguageChoices: [String] {
        let configuredCodes = Set(
            configuredLanguageChoices.map { LanguageDetection.languageCode(of: $0).lowercased() })
        return Self.commonLocales.filter {
            !configuredCodes.contains(LanguageDetection.languageCode(of: $0).lowercased())
        }
    }

    private var allCandidateLocales: [String] {
        var list = configuredLanguageChoices
        var seenCodes = Set(list.map { LanguageDetection.languageCode(of: $0).lowercased() })
        for id in Self.commonLocales {
            let code = LanguageDetection.languageCode(of: id).lowercased()
            if seenCodes.insert(code).inserted {
                list.append(id)
            }
        }
        return list
    }

    enum Tab: String, CaseIterable {
        case summary = "Summary"
        case ask = "Ask AI"
        case transcript = "Transcript"
        case notes = "My notes"
    }

    init(meeting: Meeting, preferNotes: Bool = false) {
        _meeting = State(initialValue: meeting)
        _baseline = State(initialValue: meeting)
        _tab = State(initialValue: Self.initialTab(preferNotes: preferNotes))
    }

    /// Landing tab when someone opens a meeting from the library. Everything
    /// starts on Summary; a task from a note without audio opens the note.
    static func initialTab(preferNotes: Bool) -> Tab {
        preferNotes ? .notes : .summary
    }

    var body: some View {
        let fresh = freshMeeting
        let live = liveTranscription
        let liveStage = isLiveStage
        let phase = app.pipelinePhase(for: fresh)
        let postStop: Bool = {
            guard !liveStage else { return false }
            switch phase {
            case .finishing, .transcribing, .enhancing: return true
            default: return false
            }
        }()
        let canRetranscribe = app.canTranscribeAgain(fresh, hasAudio: audioUsable == true)
        let audioKey = "\(fresh.audioMicPath ?? "")|\(fresh.audioSystemPath ?? "")|\(fresh.status.rawValue)"
        let textReady = !liveStage && live == nil && SpeakerRename.canRename(
            status: fresh.status, stage: app.processingStage(for: meeting.id))
        let needsTranscript = !liveStage && (tab == .transcript || tab == .ask)
        // Reload the final speaker labels as soon as notes start, even though
        // the meeting's status is still processing.
        let segmentTaskKey = needsTranscript
            ? "\(live != nil)-\(textReady)-\(app.transcriptRevisions[meeting.id] ?? 0)"
            : nil
        let canRename = textReady && requestedTranscript == segmentTaskKey && transcript.phase == .loaded
        let rename: ((TranscriptSegment) -> Void)? = canRename ? { line in beginRename(line) } : nil

        VStack(spacing: 0) {
            header(
                fresh: fresh,
                phase: phase,
                liveStage: liveStage,
                canRetranscribe: canRetranscribe)
            Rectangle().fill(Theme.border).frame(height: 1)
            if let missingAudio, fresh.status == .ready {
                InlineNoticeBanner(tone: .warning, text: missingAudio).padding(.horizontal, 22).padding(.top, 12)
            }
            if liveStage {
                liveContent
            } else {
                switch tab {
                case .summary:
                    MeetingSummaryView(
                        meeting: fresh,
                        document: enhancedDocument,
                        isProcessing: postStop,
                        audioUsable: audioUsable != false,
                        onAsk: { question in
                            pendingQuestion = question
                            selectTab(.ask)
                        },
                        onBeforeEnhance: { flushPendingSave() })
                case .transcript:
                    MeetingTranscriptView(
                        segments: transcript.segments,
                        loadPhase: transcript.phase,
                        live: live,
                        isProcessing: postStop,
                        processingTitle: app.processingTitle(for: meeting.id),
                        processingProgress: app.processingProgress(for: meeting.id),
                        meetingLanguage: fresh.language,
                        candidateLocales: allCandidateLocales,
                        playback: playback,
                        autoscroll: $autoscroll,
                        selectedID: $selectedSegmentID,
                        search: $transcriptSearch,
                        speakerFilter: $speakerFilter,
                        scrollToSegmentID: $scrollToSegmentID,
                        jumpHighlightQuery: jumpHighlightQuery,
                        onRename: rename,
                        audioUsable: audioUsable != false,
                        onRetry: { loadSegments() },
                        onTranscribeAgain: canRetranscribe
                            ? { Task { await app.transcribeAgain(meetingID: meeting.id) } } : nil,
                        onTranscribeAgainWithLanguage: canRetranscribe
                            ? { pendingRetranscribeLocale = $0 } : nil)
                case .ask:
                    if transcript.segments.isEmpty, case .failed = transcript.phase {
                        InlineNoticeBanner(
                            text: "Couldn’t load the transcript for Ask.",
                            actionTitle: "Retry", onAction: loadSegments)
                            .padding(24)
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else if transcript.segments.isEmpty && transcript.phase != .loaded {
                        ProgressView("Loading meeting…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        MeetingAskView(
                            meeting: fresh,
                            segments: transcript.segments,
                            audioUsable: audioUsable != false,
                            pendingQuestion: $pendingQuestion,
                            onJumpToSeconds: { seconds in
                                applyJump(
                                    TranscriptJump(
                                        meetingID: meeting.id,
                                        segmentID: nil,
                                        seconds: seconds,
                                        highlightQuery: nil))
                            })
                    }
                case .notes:
                    notesEditor
                }
            }
        }
        .task(id: segmentTaskKey) {
            guard let segmentTaskKey, requestedTranscript != segmentTaskKey else { return }
            requestedTranscript = segmentTaskKey
            loadSegments()
        }
        .task(id: "\(audioKey)|\(app.transcriptRevisions[meeting.id] ?? 0)") {
            guard let db = app.database else { return }
            let found = await TaskSupport.runDetached { (try? db.canRecord(into: fresh)) ?? false }
            guard !Task.isCancelled else { return }
            canRecord = found
        }
        .task(id: audioKey) {
            reloadPlayback(for: fresh)
            let micPath = fresh.audioMicPath
            let sysPath = fresh.audioSystemPath
            missingAudio = nil
            audioUsable = nil
            if micPath == nil && sysPath == nil { return }
            let exists = await Task.detached(priority: .utility) {
                let fm = FileManager.default
                let hasMic = micPath.map { fm.fileExists(atPath: $0) } ?? false
                let hasSys = sysPath.map { fm.fileExists(atPath: $0) } ?? false
                let usable = [micPath, sysPath].compactMap { $0 }.contains {
                    RecordedAudio.canTranscribe(URL(fileURLWithPath: $0))
                }
                return (mic: hasMic, system: hasSys, usable: usable)
            }.value
            guard !Task.isCancelled else { return }
            audioUsable = exists.usable
            if !exists.mic && !exists.system {
                missingAudio = "Recorded audio is unavailable. The saved transcript and notes are still here."
            } else if micPath != nil && !exists.mic {
                missingAudio = "Microphone track unavailable."
                    + (exists.usable ? " Playback and re-transcription can only use system audio." : "")
            } else if sysPath != nil && !exists.system {
                missingAudio = "System track unavailable."
                    + (exists.usable ? " Playback and re-transcription can only use the microphone." : "")
            }
        }
        .onChange(of: textReady) { _, ready in
            if !ready {
                renaming = nil
                requestedTranscript = nil
            }
        }
        .onChange(of: fresh) { _, stored in
            meeting = Meeting.mergingEditorEdits(meeting, baseline: baseline, into: stored)
            baseline = stored
        }
        .onAppear {
            if let jump = app.consumeTranscriptJump(for: meeting.id) {
                applyJump(jump)
            }
        }
        .onChange(of: app.pendingTranscriptJump) {
            if let jump = app.consumeTranscriptJump(for: meeting.id) {
                applyJump(jump)
            }
        }
        .onChange(of: transcript.phase) { _, phase in
            guard case .loaded = phase else { return }
            speakerFilter = TranscriptQuery.retainedSpeakerFilter(
                speakerFilter, in: transcript.segments)
            if let jump = deferredJump {
                deferredJump = nil
                resolveLoadedJump(jump)
            }
        }
        .onChange(of: playback.state) { _, state in
            if state == .ready, let pendingSeek {
                playback.seek(to: pendingSeek)
                self.pendingSeek = nil
            } else if case .failed = state {
                pendingSeek = nil
            }
        }
        .onChange(of: app.recorder.isBusy) { _, busy in
            if busy { playback.stopAndRelease() }
            else { reloadPlayback(for: freshMeeting) }
        }
        .onChange(of: app.dictation.phase.isActive) { _, active in
            if active {
                playback.stopAndRelease()
            } else if !isLiveStage {
                reloadPlayback(for: freshMeeting)
            }
        }
        .task(id: "\(meeting.id)|\(app.askHistoryRevision)") {
            askMessageCount = (try? app.database?.askMessageCount(forMeetingID: meeting.id)) ?? 0
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            flushPendingSave()
        }
        .onDisappear {
            flushPendingSave()
            playback.stopAndRelease()
        }
        .alert(
            "Rename speaker",
            isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { rename in
            TextField("Name", text: $renameSpeakerTo)
            Button("Rename") { apply(rename) }
            Button("Cancel", role: .cancel) {}
        } message: { rename in
            Text(rename.scope)
        }
        .alert("Transcribe this recording again?", isPresented: $confirmTranscribeAgain) {
            Button("Transcribe again") {
                Task { await app.transcribeAgain(meetingID: meeting.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.retranscriptionWarning)
        }
        .alert(
            pendingRetranscribeTitle,
            isPresented: Binding(
                get: { pendingRetranscribeLocale != nil },
                set: { if !$0 { pendingRetranscribeLocale = nil } }),
            presenting: pendingRetranscribeLocale
        ) { localeID in
            Button("Re-transcribe") {
                pendingRetranscribeLocale = nil
                Task { await app.transcribeAgain(meetingID: meeting.id, language: localeID) }
            }
            Button("Change label only") {
                pendingRetranscribeLocale = nil
                var updated = freshMeeting
                updated.language = localeID
                app.update(updated)
            }
            Button("Cancel", role: .cancel) { pendingRetranscribeLocale = nil }
        } message: { _ in
            Text(Self.retranscriptionWarning)
        }
        .sheet(isPresented: $showOrganizer) { OrganizerView(meetingID: meeting.id) }
        .sheet(item: $taskDraft) { TaskEditor(draft: $0) }
        .meetingDeletionConfirmation($deletingMeetingID)
    }

    static let retranscriptionWarning =
        "The transcript, speaker names, and AI notes are made again from the saved audio."

    private func beginRename(_ line: TranscriptSegment) {
        guard SpeakerRename.canRename(status: freshMeeting.status, stage: app.processingStage(for: meeting.id))
        else { return }
        renameSpeakerTo = line.speaker
        renaming = SpeakerRename(line, in: transcript.segments)
    }

    private func apply(_ rename: SpeakerRename) {
        let from = rename.line.speaker
        let to = renameSpeakerTo.trimmingCharacters(in: .whitespaces)
        guard let db = app.database, !to.isEmpty, to != from else { return }
        do {
            let stage = app.processingStage(for: rename.line.meetingID)
            guard let remembered = try rename.apply(to, in: db, stage: stage) else { return }
            if !rename.onlyThisLine {
                speakerFilter = TranscriptQuery.remappedSpeakerFilter(speakerFilter, from: from, to: to)
            }
            app.noteSpeakerRenamed()
            loadSegments()
            if remembered {
                ToastController.shared.show("Renamed to \(to) · voice remembered")
            }
        } catch {
            app.loadError = "Couldn’t rename this speaker. \(error.localizedDescription)"
        }
    }

    private var pendingRetranscribeTitle: String {
        guard let localeID = pendingRetranscribeLocale else { return "Re-transcribe?" }
        if localeID == "auto" { return "Re-transcribe with auto-detect?" }
        return "Re-transcribe in \(InspectorFormat.languageLabel(forIdentifier: localeID))?"
    }

    private func selectTab(_ next: Tab) {
        if reduceMotion {
            tab = next
        } else {
            withAnimation(.easeOut(duration: Theme.motionFast)) {
                tab = next
            }
        }
    }

    private func applyJump(_ jump: TranscriptJump) {
        tab = .transcript
        speakerFilter = nil
        transcriptSearch = ""
        jumpHighlightQuery = jump.highlightQuery ?? ""
        if case .loaded = transcript.phase {
            resolveLoadedJump(jump)
        } else {
            deferredJump = jump
        }
    }

    private func resolveLoadedJump(_ jump: TranscriptJump) {
        let target: TranscriptSegment?
        if let id = jump.segmentID {
            target = transcript.segments.first { $0.id == id }
        } else if let seconds = jump.seconds {
            target =
                transcript.segments.last(where: { $0.startSeconds <= seconds + 1.5 })
                ?? transcript.segments.first(where: { $0.startSeconds >= seconds })
        } else {
            target = nil
        }
        if let target {
            selectedSegmentID = target.id
            scrollToSegmentID = target.id
        }
        if let seekTo = jump.seconds ?? target?.startSeconds {
            pendingSeek = nil
            if playback.duration > 0 {
                playback.seek(to: seekTo)
            } else if playback.state == .preparing || playback.state == .idle {
                pendingSeek = seekTo
            }
        }
    }

    // MARK: - Header

    private var backLabel: String {
        app.sidebarDestination.title
    }

    private func header(
        fresh: Meeting,
        phase: MeetingPipelinePhase,
        liveStage: Bool,
        canRetranscribe: Bool
    ) -> some View {
        let folderName = app.folders.first { $0.id == meeting.folderID }?.name
        let dateString = MeetingHeaderMeta.dateText(
            createdAt: meeting.createdAt,
            startedAt: fresh.startedAt,
            endedAt: fresh.endedAt)
        let duration = MeetingLibrary.durationLabel(from: fresh.startedAt, to: fresh.endedAt)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    flushPendingSave()
                    guard !saveFailed else { return }
                    app.selectedMeetingID = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text(backLabel)
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverHighlight(cornerRadius: 6)
                .padding(.leading, -6)
                .accessibilityLabel("Back to \(backLabel)")

                if let folderName, !folderName.isEmpty {
                    Text("/")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                    Text(folderName)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if !liveStage {
                        if app.organizerReviews[fresh.id] != nil {
                            Button("Review suggestions") {
                                flushPendingSave()
                                if !saveFailed { showOrganizer = true }
                            }
                            .font(.system(size: 12, weight: .medium))
                            .granipaSecondaryControl()
                            .help("Project, related notes and follow-ups found for this meeting")
                        }
                        if canRecord, tab == .notes {
                            headerIconButton("record.circle", help: app.recordBlocked ?? "Record into this note") {
                                flushPendingSave()
                                if !saveFailed { app.startRecording(meetingID: meeting.id) }
                            }
                            .disabled(app.recordBlocked != nil)
                        }
                        exportMenu
                    }
                    actionsMenu(fresh: fresh, canRetranscribe: canRetranscribe)
                }
            }

            TextField("Title", text: $meeting.title, axis: .vertical)
                .font(Theme.meetingTitleFont)
                .tracking(-0.4)
                .foregroundStyle(Theme.textPrimary)
                .textFieldStyle(.plain)
                .lineLimit(1...2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Meeting title")
                .onChange(of: meeting.title) { scheduleSave() }

            HStack(spacing: 8) {
                Text(dateString)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                if let duration {
                    Text("·")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                    Text(duration)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
                // While recording, the card below says it, with the time and Stop.
                if phase.isLive, !liveStage {
                    AnimatedStatusBadge(status: .loading, text: phase.label)
                    // Summary has its own, next to what is being written.
                    if isEnhancing, tab != .summary {
                        Button("Stop") {
                            app.cancelEnhancement(meetingID: fresh.id)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .buttonStyle(.plain)
                        .hoverHighlight(cornerRadius: 5)
                        .help("Cancel note generation")
                    }
                }
                Spacer(minLength: 0)
            }

            if !liveStage {
                if fresh.hasAudio || canRecord && tab != .notes {
                    MeetingPlaybackBar(playback: playback, meeting: fresh)
                        .padding(.top, 2)
                }
                tabBar
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, liveStage ? 14 : 0)
        .frame(maxWidth: liveStage ? .infinity : Theme.maxReadingColumnWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(Theme.canvasBg)
    }

    private func headerIconButton(
        _ icon: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        IconActionButton(systemImage: icon, help: help, size: 28, iconSize: 12.5, action: action)
    }

    private var folderSection: some View {
        Menu("Move to project") {
            Button("No project") {
                meeting.folderID = nil
                scheduleSave()
            }
            ForEach(app.folders) { folder in
                Button(folder.team.map { "\($0) / \(folder.name)" } ?? folder.name) {
                    meeting.folderID = folder.id
                    scheduleSave()
                }
            }
        }
    }

    private var exportMenu: some View {
        Menu {
            MeetingExportMenuItems(
                meeting: freshMeeting,
                database: app.database,
                folder: app.folders.first { $0.id == meeting.folderID },
                beforeExport: { flushPendingSave() })
            if let draft = freshMeeting.emailDraft, !draft.isEmpty {
                Button("Copy email") { MeetingExporter.copyToPasteboard(draft, toast: "Email copied") }
            }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
                .font(.system(size: 12.5, weight: .medium))
                .toolbarControl()
        }
        .neutralBorderlessMenu()
        .fixedSize()
        .help("Export or copy")
    }

    private func actionsMenu(fresh: Meeting, canRetranscribe: Bool) -> some View {
        Menu {
            folderSection
            MeetingNotesMenu(meeting: fresh, flush: {
                flushPendingSave()
                return !saveFailed
            })
            if fresh.isMeetingSource, fresh.status == .ready {
                Button("Find related work…") {
                    flushPendingSave()
                    if !saveFailed { showOrganizer = true }
                }
            }
            if fresh.hasAudio {
                Button("Transcribe again…") { confirmTranscribeAgain = true }
                    .disabled(!canRetranscribe)
                Menu("Re-transcribe in…") {
                    ForEach(configuredLanguageChoices, id: \.self) { id in
                        Button(InspectorFormat.languageLabel(forIdentifier: id)) {
                            pendingRetranscribeLocale = id
                        }
                    }
                    Divider()
                    Button("Auto-detect") {
                        pendingRetranscribeLocale = "auto"
                    }
                    ForEach(secondaryLanguageChoices, id: \.self) { id in
                        Button(InspectorFormat.languageLabel(forIdentifier: id)) {
                            pendingRetranscribeLocale = id
                        }
                    }
                }
                .disabled(!canRetranscribe)
            }
            Divider()
            Button("Delete meeting", role: .destructive) {
                deletingMeetingID = meeting.id
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .neutralBorderlessMenu(tint: Theme.textSecondary)
        .hoverHighlight(cornerRadius: 6)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("Meeting actions")
    }

    private var tabBar: some View {
        let items = Tab.allCases.map { item in
            UnderlinedTabItem(
                id: item, title: item.rawValue, count: item == .ask ? askMessageCount : nil,
                showDot: item == .notes && !meeting.notesMarkdown.isEmpty, dotColor: Theme.textTertiary)
        }
        return UnderlinedTabStrip(
            items: items,
            selection: tab,
            underlineColor: Theme.accent,
            underlineID: "detail-tab",
            spacing: 20,
            scrollable: true,
            showBottomHairline: false,
            onSelect: selectTab
        )
        .padding(.top, 4)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Live stage

    private var liveHasTranscript: Bool {
        guard let live = liveTranscription else { return false }
        let state = LiveStage.state(
            isRecording: app.recorder.isRecording,
            isStarting: app.recorder.isStarting,
            transcriptionPhase: live.phase)
        guard let state, state.isCapturing else { return false }
        if case .failed = live.phase { return false }
        return true
    }

    private var liveContent: some View {
        GeometryReader { proxy in
            let arrangement = LiveStageLayout.arrangement(
                width: proxy.size.width, hasTranscript: liveHasTranscript)
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.spaceL) {
                        LiveRecordingView(meeting: meeting, quickNote: focusQuickNote)
                            .frame(maxWidth: .infinity)
                        switch arrangement {
                        case .notesBesideTranscript:
                            HStack(alignment: .top, spacing: Theme.spaceL) {
                                if let live = liveTranscription, liveHasTranscript {
                                    LiveTranscriptPanel(live: live)
                                }
                                liveNotesCard
                                    .frame(minWidth: 280, maxWidth: 400)
                            }
                        case .stacked:
                            if let live = liveTranscription, liveHasTranscript {
                                LiveTranscriptPanel(live: live)
                            }
                            liveNotesCard
                        }
                    }
                    .padding(Theme.spaceXL)
                    // The notes take what is left of the window.
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
                }
                .onChange(of: quickNoteScrolls) { _, _ in
                    scrollProxy.scrollTo(LiveNotesAnchor.cardID, anchor: .top)
                }
            }
        }
    }

    private func focusQuickNote() {
        notesFocused = true
        quickNoteScrolls += 1
    }

    private var liveNotesCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Notes")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.spaceL)
                .padding(.top, 14)
                .padding(.bottom, 6)
            notesTextEditor
                .padding(.horizontal, Theme.spaceL)
                .padding(.bottom, Theme.spaceL)
                .frame(minHeight: 76, idealHeight: 76, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .id(LiveNotesAnchor.cardID)
        .card(cornerRadius: Theme.radiusM)
    }

    // MARK: - Notes

    private var notesTextEditor: some View {
        TextEditor(text: $meeting.notesMarkdown)
            .font(.system(size: 14.5))
            .lineSpacing(5)
            .foregroundStyle(Theme.textPrimary)
            .scrollContentBackground(.hidden)
            .focused($notesFocused)
            .onChange(of: meeting.notesMarkdown) { scheduleSave() }
            // The editor insets its text; line it up with what is around it.
            .padding(.leading, -5)
            .overlay(alignment: .topLeading) {
                if meeting.notesMarkdown.isEmpty {
                    Text(isLiveStage ? "Write notes while you record." : "Write your notes or start with an outline.")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.textTertiary)
                        .allowsHitTesting(false)
                }
            }
    }

    private var notesEditor: some View {
        let words = meeting.notesMarkdown.split(whereSeparator: \.isWhitespace).count
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if !notesPreview {
                        NoteOutlineMenu(projectID: meeting.folderID, markdown: $meeting.notesMarkdown)
                    }
                    Button {
                        notesPreview.toggle()
                    } label: {
                        Label(notesPreview ? "Edit" : "Preview", systemImage: notesPreview ? "pencil" : "eye")
                    }
                    .granipaSecondaryControl()
                    .disabled(!notesPreview && words == 0)
                    .help(notesPreview ? "Go back to writing" : words == 0 ? "Write something first" : "See the notes with their formatting")
                    Spacer()
                    let open = app.taskCatalog.openCounts[meeting.id, default: 0]
                    if open > 0 {
                        Button(open == 1 ? "1 open task" : "\(open) open tasks") { selectTab(.summary) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.textSecondary)
                            .hoverHighlight(cornerRadius: 5)
                            .help("See them in Summary")
                    }
                    Button {
                        flushPendingSave()
                        guard !saveFailed else { return }
                        taskDraft = TaskDraft(meetingID: meeting.id)
                    } label: {
                        Label("Add task", systemImage: "plus")
                    }
                    .granipaSecondaryControl()
                }
                .font(.system(size: 12.5, weight: .medium))
                .padding(.vertical, 16)
                if notesPreview {
                    ScrollView {
                        MarkdownBlocksView(blocks: MarkdownParser.parse(meeting.notesMarkdown))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 24)
                    }
                } else {
                    notesTextEditor.padding(.bottom, 16)
                }
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: Theme.maxReadingColumnWidth, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            HStack(spacing: 8) {
                Text(words == 1 ? "1 word" : "\(words.formatted()) words")
                    .monospacedDigit()
                Spacer()
                if saveFailed {
                    Label("Not saved", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.statusFailed)
                    Button("Retry") { flushPendingSave() }
                        .granipaSecondaryControl()
                } else {
                    Circle()
                        .fill(hasPendingSave ? Theme.statusLoading : Theme.statusDone)
                        .frame(width: 5, height: 5)
                    Text(hasPendingSave ? "Saving…" : "Saved")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 28)
            .padding(.vertical, 8)
            .frame(maxWidth: Theme.maxReadingColumnWidth)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.borderSubtle).frame(height: 1)
            }
        }
        .background(Theme.canvasBg)
    }

    // MARK: - Data

    private var liveTranscription: TranscriptionCoordinator? {
        guard let coordinator = app.transcription, coordinator.meetingID == meeting.id else {
            return nil
        }
        return coordinator
    }

    private func reloadPlayback(for fresh: Meeting) {
        guard !isLiveStage else {
            playback.stopAndRelease()
            return
        }
        playback.load(micPath: fresh.audioMicPath, systemPath: fresh.audioSystemPath)
    }

    private func loadSegments() {
        guard let db = app.database else { return }
        let meetingID = meeting.id
        transcript.reload {
            try await Task.detached(priority: .userInitiated) {
                try db.fetchSegments(meetingID: meetingID)
            }.value
        }
    }

    private func commitEdits(snapshot: Meeting, snapshotBaseline: Meeting) {
        hasPendingSave = false
        defer { app.pendingEdits.remove(snapshot.id) }
        guard let current = app.meetings.first(where: { $0.id == snapshot.id }) else {
            return
        }
        let merged = Meeting.mergingEditorEdits(
            snapshot, baseline: snapshotBaseline, into: current)
        saveFailed = merged != current && !app.update(merged)
    }

    private func flushPendingSave() {
        guard saveTask != nil || saveFailed else { return }
        saveTask?.cancel()
        saveTask = nil
        commitEdits(snapshot: meeting, snapshotBaseline: baseline)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        hasPendingSave = true
        app.pendingEdits.insert(meeting.id)
        saveFailed = false
        let snapshot = meeting
        let snapshotBaseline = baseline
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            saveTask = nil
            commitEdits(snapshot: snapshot, snapshotBaseline: snapshotBaseline)
        }
    }
}

extension Meeting {
    /// The editor-owned fields the user changed since `baseline`, applied to
    /// `current`; everything else comes from `current`, so a stale editor copy
    /// never clobbers pipeline or library writes.
    static func mergingEditorEdits(
        _ edited: Meeting, baseline: Meeting, into current: Meeting
    ) -> Meeting {
        var merged = current
        if edited.title != baseline.title { merged.title = edited.title }
        if edited.notesMarkdown != baseline.notesMarkdown { merged.notesMarkdown = edited.notesMarkdown }
        if edited.folderID != baseline.folderID { merged.folderID = edited.folderID }
        if edited.templateID != baseline.templateID { merged.templateID = edited.templateID }
        return merged
    }
}
