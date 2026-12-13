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

enum MeetingTabAccessory {
    static func actionItemCountLabel(_ count: Int) -> String? {
        count > 0 ? "\(count)" : nil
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
    @State private var hasRecordedAudioOnDisk = false
    @State private var missingAudio: String?
    @State private var renamingSpeaker: String?
    @State private var askMessageCount = 0
    @State private var renameSpeakerTo = ""
    @State private var playback = MeetingPlaybackController()
    @State private var autoscroll = false
    @State private var selectedSegmentID: String?
    @State private var scrollToSegmentID: String?
    @State private var deferredJump: TranscriptJump?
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
        case overview = "Overview"
        case enhanced = "AI Notes"
        case transcript = "Transcript"
        case actionItems = "Action Items"
        case ask = "Ask"
        case notes = "Notes"
    }

    init(meeting: Meeting, preferNotes: Bool = false) {
        _meeting = State(initialValue: meeting)
        _baseline = State(initialValue: meeting)
        _tab = State(initialValue: Self.initialTab(preferNotes: preferNotes))
    }

    /// Landing tab when someone opens a meeting from the library. Everything
    /// starts on Overview; only the Notes library routes straight to Notes.
    static func initialTab(preferNotes: Bool) -> Tab {
        preferNotes ? .notes : .overview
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
        let canRetranscribe = app.canTranscribeAgain(fresh, hasAudio: hasRecordedAudioOnDisk)
        let itemCount = app.taskCatalog.count(for: fresh.id)
        let audioKey = "\(fresh.audioMicPath ?? "")|\(fresh.audioSystemPath ?? "")|\(fresh.status.rawValue)"
        let needsTranscript = !liveStage && (tab == .transcript || tab == .ask)
        let segmentTaskKey = needsTranscript
            ? "\(live != nil)-\(fresh.status.rawValue)-\(app.transcriptRevisions[meeting.id] ?? 0)"
            : nil

        VStack(spacing: 0) {
            header(
                fresh: fresh,
                phase: phase,
                liveStage: liveStage,
                actionItemCount: itemCount,
                canRetranscribe: canRetranscribe)
            Rectangle().fill(Theme.border).frame(height: 1)
            if let missingAudio, fresh.status == .ready {
                InlineNoticeBanner(tone: .warning, text: missingAudio).padding(.horizontal, 22).padding(.top, 12)
            }
            if liveStage {
                liveContent
            } else {
                switch tab {
                case .overview:
                    MeetingOverviewView(
                        meeting: fresh,
                        isProcessing: postStop,
                        onOpenNotes: { selectTab(.notes) },
                        onOpenEnhanced: { selectTab(.enhanced) },
                        onOpenActionItems: { selectTab(.actionItems) },
                        onBeforeEnhance: { flushPendingSave() })
                case .enhanced:
                    EnhancedNotesView(
                        meetingID: meeting.id,
                        document: enhancedDocument,
                        isProcessing: postStop,
                        onBeforeEnhance: { flushPendingSave() })
                case .transcript:
                    MeetingTranscriptView(
                        segments: transcript.segments,
                        loadPhase: transcript.phase,
                        live: live,
                        isProcessing: postStop,
                        processingStage: app.processingStage(for: meeting.id),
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
                        onRename: { speaker in
                            renameSpeakerTo = speaker
                            renamingSpeaker = speaker
                        },
                        onRetry: { loadSegments() },
                        onTranscribeAgain: canRetranscribe
                            ? { Task { await app.transcribeAgain(meetingID: meeting.id) } } : nil,
                        onTranscribeAgainWithLanguage: canRetranscribe
                            ? { localeID in
                                Task {
                                    await app.transcribeAgain(
                                        meetingID: meeting.id, language: localeID)
                                }
                            } : nil)
                case .actionItems:
                    MeetingActionItemsView(meeting: fresh)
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
        .task(id: audioKey) {
            reloadPlayback(for: fresh)
            let micPath = fresh.audioMicPath
            let sysPath = fresh.audioSystemPath
            missingAudio = nil
            if micPath == nil && sysPath == nil {
                hasRecordedAudioOnDisk = false
                return
            }
            let exists = await Task.detached(priority: .utility) {
                let fm = FileManager.default
                let hasMic = micPath.map { fm.fileExists(atPath: $0) } ?? false
                let hasSys = sysPath.map { fm.fileExists(atPath: $0) } ?? false
                return (mic: hasMic, system: hasSys)
            }.value
            guard !Task.isCancelled else { return }
            hasRecordedAudioOnDisk = exists.mic || exists.system
            if !hasRecordedAudioOnDisk {
                missingAudio = "Recorded audio is unavailable. The saved transcript and notes are still here."
            } else if micPath != nil && !exists.mic {
                missingAudio = "Microphone track unavailable. Playback and re-transcription can only use system audio."
            } else if sysPath != nil && !exists.system {
                missingAudio = "System track unavailable. Playback and re-transcription can only use the microphone."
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
                get: { renamingSpeaker != nil },
                set: { if !$0 { renamingSpeaker = nil } })
        ) {
            TextField("Name", text: $renameSpeakerTo)
            Button("Rename") {
                if let from = renamingSpeaker, let db = app.database {
                    let to = renameSpeakerTo.trimmingCharacters(in: .whitespaces)
                    if !to.isEmpty, to != from {
                        let remembered: Bool
                        do {
                            remembered = try db.renameSpeakerAndEnrollVoiceprint(
                                meetingID: meeting.id, from: from, to: to)
                        } catch {
                            app.loadError = "Couldn’t rename this speaker. \(error.localizedDescription)"
                            renamingSpeaker = nil
                            return
                        }
                        speakerFilter = TranscriptQuery.remappedSpeakerFilter(
                            speakerFilter, from: from, to: to)
                        app.noteSpeakerRenamed()
                        loadSegments()
                        if remembered {
                            ToastController.shared.show("Renamed to \(to) · voice remembered")
                        }
                    }
                }
                renamingSpeaker = nil
            }
            Button("Cancel", role: .cancel) { renamingSpeaker = nil }
        } message: {
            Text("Applies to every line by this speaker in the meeting.")
        }
        .alert("Transcribe this recording again?", isPresented: $confirmTranscribeAgain) {
            Button("Transcribe again") {
                Task { await app.transcribeAgain(meetingID: meeting.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The transcript, speaker names, and AI notes are made again from the saved audio.")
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
            Text("Re-transcribing rebuilds the transcript and AI notes from the saved audio using the chosen language.")
        }
        .sheet(isPresented: $showOrganizer) { OrganizerView(meetingID: meeting.id) }
        .sheet(item: $taskDraft) { TaskEditor(draft: $0) }
        .meetingDeletionConfirmation($deletingMeetingID)
    }

    private var pendingRetranscribeTitle: String {
        guard let localeID = pendingRetranscribeLocale else { return "Re-transcribe?" }
        if localeID == "auto" { return "Re-transcribe with auto-detect?" }
        return "Re-transcribe in \(InspectorFormat.languageLabel(forIdentifier: localeID))?"
    }

    private func selectLanguage(_ localeID: String, fresh: Meeting, canRetranscribe: Bool) {
        guard localeID != fresh.language else { return }
        if canRetranscribe {
            pendingRetranscribeLocale = localeID
        } else {
            var updated = fresh
            updated.language = localeID
            app.update(updated)
        }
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
        if app.sidebarDestination == .tasks { return "Tasks" }
        if app.sidebarDestination == .notes { return "Notes" }
        return AppNavigation.resolvedAppDestination(app.sidebarDestination) == .home ? "Home" : "Back"
    }

    private func header(
        fresh: Meeting,
        phase: MeetingPipelinePhase,
        liveStage: Bool,
        actionItemCount: Int,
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
                        Button {
                            selectTab(.ask)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(Theme.accentLight)
                                Text("Ask")
                                    .font(.system(size: 12, weight: .medium))
                            }
                        }
                        .granipaAskControl()
                        .help("Ask about this meeting")
                        .accessibilityLabel("Ask about this meeting")
                    }
                    if !liveStage && fresh.isMeetingSource && fresh.status == .ready {
                        let pending = app.organizerReviews[fresh.id] != nil
                        Button {
                            flushPendingSave()
                            if !saveFailed { showOrganizer = true }
                        } label: {
                            Image(systemName: pending ? "tray.full.fill" : "tray")
                                .toolbarControl(active: pending)
                        }
                        .buttonStyle(.plain)
                        .help("Review project, related notes and follow-ups")
                        .accessibilityLabel("Meeting organizer")
                    }
                    if !liveStage {
                        MeetingNotesMenu(meeting: fresh, flush: {
                            flushPendingSave()
                            return !saveFailed
                        })
                    }
                    HStack(spacing: 2) {
                        if !fresh.hasAudio, tab == .notes, !liveStage {
                            headerIconButton("record.circle", help: "Record into this note") {
                                flushPendingSave()
                                if !saveFailed { app.startRecording(meetingID: meeting.id) }
                            }
                            .disabled(app.recorder.isBusy)
                            headerIconButton("doc.on.doc", help: "Copy note") {
                                MeetingExporter.copyToPasteboard(meeting.notesMarkdown, toast: "Note copied")
                            }
                            .disabled(meeting.notesMarkdown.isEmpty)
                        } else {
                            headerIconButton("doc.on.doc", help: "Copy transcript") {
                                if let db = app.database {
                                    MeetingExporter.copyTranscript(meeting: fresh, database: db)
                                }
                            }
                        }
                        headerIconButton("square.and.arrow.up", help: "Export as Markdown") {
                            flushPendingSave()
                            if let db = app.database {
                                MeetingExporter.exportViaSavePanel(
                                    meeting: freshMeeting, database: db,
                                    folder: app.folders.first { $0.id == meeting.folderID })
                            }
                        }
                        actionsMenu(fresh: fresh, canRetranscribe: canRetranscribe)
                    }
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
                Text("·")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                languageMenu(fresh: fresh, canRetranscribe: canRetranscribe)
                if phase.isLive {
                    AnimatedStatusBadge(
                        status: fresh.status == .recording ? .danger : .loading,
                        text: phase.label)
                    if isEnhancing {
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
                if fresh.hasAudio || tab != .notes {
                    MeetingPlaybackBar(playback: playback, meeting: fresh)
                        .padding(.top, 2)
                }
                tabBar(actionItemCount: actionItemCount)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, liveStage ? 14 : 0)
        .background(Theme.canvasBg)
    }

    private func headerIconButton(
        _ icon: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        IconActionButton(systemImage: icon, help: help, size: 28, iconSize: 12.5, action: action)
    }

    private func languageMenu(fresh: Meeting, canRetranscribe: Bool) -> some View {
        Menu {
            ForEach(configuredLanguageChoices, id: \.self) { id in
                languageMenuItem(id, current: fresh.language, fresh: fresh, canRetranscribe: canRetranscribe)
            }
            Divider()
            Button {
                selectLanguage("auto", fresh: fresh, canRetranscribe: canRetranscribe)
            } label: {
                if fresh.language == "auto" {
                    Label("Auto-detect", systemImage: "checkmark")
                } else {
                    Text("Auto-detect")
                }
            }
            Menu("More languages") {
                ForEach(secondaryLanguageChoices, id: \.self) { id in
                    languageMenuItem(
                        id, current: fresh.language, fresh: fresh, canRetranscribe: canRetranscribe)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(InspectorFormat.languageLabel(forIdentifier: fresh.language))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .opacity(0.65)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .neutralBorderlessMenu(tint: Theme.textSecondary)
        .fixedSize()
        .help("Change language or re-transcribe from saved audio")
        .accessibilityLabel("Transcript language")
    }

    @ViewBuilder
    private func languageMenuItem(
        _ id: String,
        current: String,
        fresh: Meeting,
        canRetranscribe: Bool
    ) -> some View {
        let label = InspectorFormat.languageLabel(forIdentifier: id)
        Button {
            selectLanguage(id, fresh: fresh, canRetranscribe: canRetranscribe)
        } label: {
            if current == id {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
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

    private var templateSection: some View {
        Menu("Template") {
            Button("Default template") {
                meeting.templateID = nil
                scheduleSave()
            }
            ForEach(app.templates) { template in
                Button(template.name) {
                    meeting.templateID = template.id
                    scheduleSave()
                }
            }
        }
    }

    private func actionsMenu(fresh: Meeting, canRetranscribe: Bool) -> some View {
        Menu {
            folderSection
            templateSection
            Divider()
            MeetingExportMenuItems(
                meeting: freshMeeting,
                database: app.database,
                folder: app.folders.first { $0.id == meeting.folderID },
                beforeExport: { flushPendingSave() })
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
            if let draft = fresh.emailDraft, !draft.isEmpty {
                Button("Copy email") {
                    MeetingExporter.copyToPasteboard(draft, toast: "Email copied")
                }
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
        .accessibilityLabel("Meeting actions")
    }

    private func tabBar(actionItemCount: Int) -> some View {
        let items = Tab.allCases.map { item -> UnderlinedTabItem<Tab> in
            let dotColor: Color = isEnhancing ? Theme.statusProcessing : Theme.statusFailed
            let showDot = item == .enhanced
                && (isEnhancing || app.enhancementError(for: meeting.id) != nil)
            let count: Int? = {
                switch item {
                case .actionItems: return actionItemCount > 0 ? actionItemCount : nil
                case .ask: return askMessageCount > 0 ? askMessageCount : nil
                default: return nil
                }
            }()
            return UnderlinedTabItem(
                id: item, title: item == .actionItems ? "Tasks" : item.rawValue, count: count, showDot: showDot, dotColor: dotColor)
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
                    .frame(maxWidth: .infinity)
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
                .frame(height: 260)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            .overlay(alignment: .topLeading) {
                if meeting.notesMarkdown.isEmpty {
                    Text(isLiveStage ? "Write notes while you record." : "Write your notes or start with an outline. Markdown is supported.")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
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
                    Spacer()
                    let open = app.taskCatalog.openCounts[meeting.id, default: 0]
                    if open > 0 {
                        Button("\(open) open") { selectTab(.actionItems) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.textSecondary)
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
