import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import os

@MainActor
@Observable
final class AppState {
    private(set) var database: AppDatabase?
    let recorder = RecordingEngine()
    let calendar = CalendarService()
    let detector = MeetingDetector()
    @ObservationIgnored private let apiServer = APIServer()
    @ObservationIgnored private var apiRestartTask: Task<Void, Never>?
    @ObservationIgnored private var webhookLoop: Task<Void, Never>?
    @ObservationIgnored private var clipboardMonitor: ClipboardMonitor?
    @ObservationIgnored private var autoStopTask: Task<Void, Never>?
    @ObservationIgnored private var recordingStartTask: Task<Void, Never>?
    @ObservationIgnored private var newlyCreatedRecordingID: String?
    /// Segments the meeting already had when the current pass started.
    @ObservationIgnored private var earlierPassSegmentIDs: Set<String> = []
    private(set) var transcription: TranscriptionCoordinator?
    private(set) var processor: MeetingProcessor?
    let dictation = DictationController.shared
    var meetings: [Meeting] = []
    var templates: [MeetingTemplate] = []
    var webhooks: [Webhook] = []
    var folders: [Folder] = []
    var selectedFolderID: String?
    var searchQuery = ""
    var selectedMeetingID: String?
    var sidebarDestination: SidebarDestination = .home
    var homeLibraryFilter: HomeLibraryFilter = .all
    var loadError: String?
    /// One-shot target consumed by `MeetingDetailView` when opening a search hit or Ask citation.
    var pendingTranscriptJump: TranscriptJump?
    /// Non-nil when the selected AI CLI is missing or reported as signed out.
    private(set) var aiProviderIssue: String?
    /// True once the user explicitly dismissed the current provider notice this session.
    var dismissedProviderIssue = false
    /// Active sequential batch enhancement progress (`(completed, total)`), nil when idle.
    private(set) var batchEnhanceProgress: (current: Int, total: Int)?
    @ObservationIgnored private var batchEnhanceTask: Task<Void, Never>?
    @ObservationIgnored private var healthCheckTask: Task<Void, Never>?
    /// Bumped whenever a meeting's speaker is renamed so observers (like the
    /// right-hand inspector) reload fresh speaker totals.
    private(set) var speakerRenameRevision = 0
    /// Bumped when an Ask thread is saved or deleted so tab badges and history refresh.
    private(set) var askHistoryRevision = 0
    /// Opens the cross-meeting Ask AI workspace modal from anywhere (⌘J / Sidebar / Home).
    var showGlobalAsk = false
    /// Why the local REST API is not listening, or nil when it is (or is disabled).
    private(set) var apiServerError: String?

    func noteSpeakerRenamed() {
        speakerRenameRevision &+= 1
    }

    func noteAskHistoryChanged() {
        askHistoryRevision &+= 1
    }

    func openMeeting(_ id: String, jumpingTo jump: TranscriptJump? = nil) {
        pendingTranscriptJump = jump
        sidebarDestination = .home
        selectedMeetingID = id
    }

    func consumeTranscriptJump(for meetingID: String) -> TranscriptJump? {
        guard let jump = pendingTranscriptJump, jump.meetingID == meetingID else { return nil }
        pendingTranscriptJump = nil
        return jump
    }

    var processingMeetingID: String? { processor?.processingMeetingID }
    var enhancingMeetingIDs: Set<String> { processor?.enhancingMeetingIDs ?? [] }

    func processingStage(for meetingID: String) -> MeetingProcessor.Stage? {
        processingMeetingID == meetingID ? processor?.stage : nil
    }

    func processingProgress(for meetingID: String) -> Double? {
        processingMeetingID == meetingID ? processor?.stageProgress : nil
    }

    func workStartedAt(for meetingID: String) -> Date? {
        processor?.workStartedAt[meetingID]
    }

    func activeEnhanceLabel(for meetingID: String) -> String {
        processor?.activeEnhanceLabels[meetingID] ?? AskPreferences.activeProviderSummary()
    }

    func cancelEnhancement(meetingID: String) {
        processor?.cancelEnhancement(meetingID: meetingID)
        ToastController.shared.show("Cancelled note generation")
    }

    func setAIProviderIssue(_ issue: String?) {
        if aiProviderIssue != issue {
            aiProviderIssue = issue
            if issue != nil {
                dismissedProviderIssue = false
            }
        }
    }

    func refreshAIProviderHealth(force: Bool = false) {
        healthCheckTask?.cancel()
        let providerID = LLMProviders.currentID
        healthCheckTask = Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                await LLMProviders.checkHealth(providerID: providerID, useCache: !force)
            }.value
            guard !Task.isCancelled, let self else { return }
            let current = LLMProviders.currentID
            guard current == providerID else { return }
            switch status {
            case .healthy:
                self.setAIProviderIssue(nil)
            case .missing, .signedOut:
                self.setAIProviderIssue(status.issueMessage)
            case .unknown:
                if force { self.setAIProviderIssue(nil) }
            }
        }
    }

    func enhancePendingMeetings(_ meetingIDs: [String]) {
        guard batchEnhanceTask == nil, !meetingIDs.isEmpty else { return }
        let ids = meetingIDs
        batchEnhanceProgress = (current: 0, total: ids.count)
        batchEnhanceTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.batchEnhanceProgress = nil
                self.batchEnhanceTask = nil
            }
            var succeeded = 0
            for (index, id) in ids.enumerated() {
                guard !Task.isCancelled else { break }
                self.batchEnhanceProgress = (current: index + 1, total: ids.count)
                let outcome = await self.enhance(meetingID: id)
                switch outcome {
                case .ran:
                    succeeded += 1
                case .failed(let message):
                    if MeetingProcessor.looksLikeAuthFailure(message) {
                        // Stop early instead of failing every remaining meeting with the same auth error.
                        return
                    }
                case .nothingToEnhance, .alreadyRunning, nil:
                    break
                }
            }
            if succeeded > 0 {
                let label = succeeded == 1 ? "Enhanced 1 meeting" : "Enhanced \(succeeded) meetings"
                ToastController.shared.show(label)
            }
        }
    }

    func cancelBatchEnhance() {
        batchEnhanceTask?.cancel()
        batchEnhanceTask = nil
        batchEnhanceProgress = nil
    }

    func enhancementError(for meetingID: String) -> String? {
        processor?.enhanceErrors[meetingID]
    }

    var transcriptRevisions: [String: Int] { processor?.transcriptRevisions ?? [:] }

    var selectedMeeting: Meeting? {
        guard let id = selectedMeetingID else { return nil }
        return meetings.first { $0.id == id }
    }

    func pipelinePhase(for meeting: Meeting) -> MeetingPipelinePhase {
        MeetingPipeline.phase(
            status: meeting.status,
            isRecording: recorder.isRecording && recorder.meetingID == meeting.id,
            // Keyed on the coordinator: it outlives the recorder's meeting
            // while it drains after Stop (`.finishing`).
            transcriptionPhase: transcription?.meetingID == meeting.id ? transcription?.phase : nil,
            isEnhancing: enhancingMeetingIDs.contains(meeting.id))
    }

    init() {
        do {
            let db = try AppDatabase.open()
            database = db
            processor = makeProcessor(database: db)
            meetings = try db.fetchMeetings()
            recoverInterruptedMeetings(database: db)
            templates = try db.fetchTemplates()
            webhooks = try db.fetchWebhooks()
            folders = try db.fetchFolders()
            startServices(database: db)
        } catch {
            loadError = error.localizedDescription
        }
        AppDelegate.appState = self
        calendar.start()
        setupDetection()
        setupProductivity()
        purgeOldAudio()
        _ = UpdaterManager.shared
    }

    /// Meetings a quit or crash left recording or processing: see
    /// `MeetingReprocessing.launchAction`. Re-runs go through the pipeline one
    /// at a time once launch is done.
    private func recoverInterruptedMeetings(database db: AppDatabase) {
        let unfinished = MeetingReprocessing.unfinishedAttempts()
        MeetingReprocessing.forgetAttempts()
        var interrupted: [String] = []
        for index in meetings.indices {
            let meeting = meetings[index]
            let hasAudio = meeting.status == .processing ? recordedAudio(of: meeting) != nil : false
            switch MeetingReprocessing.launchAction(
                status: meeting.status,
                hasAudio: hasAudio,
                attemptUnfinished: unfinished.contains(meeting.id))
            {
            case .keep:
                continue
            case .reprocess:
                interrupted.append(meeting.id)
            case .markReady:
                meetings[index].status = .ready
                try? db.save(meetings[index])
            }
        }
        guard !interrupted.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            for id in interrupted {
                MeetingReprocessing.recordAttempt(meetingID: id, unfinished: true)
                await self?.reprocessFromAudioAndWait(meetingID: id)
                MeetingReprocessing.recordAttempt(meetingID: id, unfinished: false)
            }
        }
    }

    #if DEBUG
    /// `--v2-fixture` launch: the runtime gate has already verified
    /// CFFIXED_USER_HOME points into a throwaway temp home, so AppDatabase and
    /// AppPaths land there naturally. Seeds deterministic rows and starts no
    /// background service, permission probe, or network loop. Does not write
    /// UserDefaults — cfprefsd ignores CFFIXED_USER_HOME.
    init(fixture: V2Fixture) {
        do {
            let db = try AppDatabase.open()
            database = db
            processor = makeProcessor(database: db)
            try V2FixtureSeeder.seed(
                fixture, into: db,
                audioDirectory: { try AppPaths.audioDirectory(meetingID: $0) })
            meetings = try db.fetchMeetings()
            templates = try db.fetchTemplates()
            webhooks = try db.fetchWebhooks()
            folders = try db.fetchFolders()
        } catch {
            loadError = error.localizedDescription
        }
    }
    #endif

    private func makeProcessor(database db: AppDatabase) -> MeetingProcessor {
        MeetingProcessor(
            database: db,
            host: .init(
                update: { [weak self] in self?.update($0) },
                folder: { [weak self] in self?.folder(for: $0) },
                reportError: { [weak self] in self?.loadError = $0 },
                onWebhookEnqueued: { [weak self] in self?.scheduleWebhookLoop() },
                onAuthStatusChanged: { [weak self] issue in self?.setAIProviderIssue(issue) }),
            transcriptBackups: { try AppPaths.transcriptBackupDirectory(create: $0) })
    }

    private func setupProductivity() {
        if let db = database {
            let monitor = ClipboardMonitor(database: db)
            monitor.start()
            clipboardMonitor = monitor
        }
        ClipboardPanelController.shared.configure(appState: self)
        DictationHistoryPanelController.shared.configure(appState: self)
        CaptionsOverlayController.shared.attach(appState: self)
        DictationOverlayController.shared.attach(dictation)
        dictation.onCommitted = { [weak self] text, duration, appName in
            self?.recordDictation(text: text, duration: duration, sourceApp: appName)
        }
        registerDictationHotkey()
        ShortcutHub.shared.rebind()
        refreshAIProviderHealth()
    }

    func setClipboardCaptureEnabled(_ enabled: Bool) {
        if enabled {
            clipboardMonitor?.start()
        } else {
            clipboardMonitor?.stop()
        }
    }

    func registerDictationHotkey() {
        let rawKeyCode = UserDefaults.standard.object(forKey: "dictationKeyCode") as? Int
        let keyCode = rawKeyCode.flatMap(UInt32.init(exactly:)) ?? UInt32(kVK_RightOption)
        let rawModifiers = UserDefaults.standard.object(forKey: "dictationModifiers") as? Int
        let modifiers = rawModifiers.flatMap(UInt32.init(exactly:)) ?? 0
        HotkeyManager.shared.register(
            id: 3,
            keyCode: keyCode,
            modifiers: modifiers,
            onPress: { DictationController.shared.handlePress(at: $0) },
            onRelease: { DictationController.shared.handleRelease(at: $0) },
            onChord: { DictationController.shared.handleChord() }
        )
        if HotkeyBinding.isModifierOnly(keyCode: keyCode, modifiers: modifiers),
            !PasteService.isTrusted
        {
            PasteService.requestTrust()
        }
    }

    func recordDictation(text: String, duration: TimeInterval, sourceApp: String?) {
        guard let db = database, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        let entry = DictationEntry.new(
            text: text, durationSeconds: duration, sourceApp: sourceApp)
        try? db.insertAndPruneDictationEntry(entry)
    }

    private func purgeOldAudio() {
        let days = UserDefaults.standard.integer(forKey: "audioRetentionDays")
        guard days > 0 else { return }
        Task { [weak self] in
            _ = await self?.purgeSavedAudio(olderThanDays: days)
        }
    }

    /// Removes saved `.m4a` directories for ready meetings older than `olderThanDays`
    /// (`nil` removes all ready audio) while keeping transcripts, notes, and tasks intact.
    @discardableResult
    func purgeSavedAudio(olderThanDays: Int?) async -> (count: Int, freedBytes: Int64) {
        guard let db = database else { return (0, 0) }
        let snapshot = meetings
        let activeID = recorder.meetingID
        let outcome = await Task.detached(priority: .utility) {
            AudioStorage.purge(
                olderThanDays: olderThanDays,
                meetings: snapshot,
                activeMeetingID: activeID)
        }.value
        guard !outcome.purgedIDs.isEmpty else { return (0, outcome.freedBytes) }
        for id in outcome.purgedIDs {
            guard recorder.meetingID != id, var fresh = try? db.fetchMeeting(id: id) else {
                continue
            }
            fresh.audioMicPath = nil
            fresh.audioSystemPath = nil
            update(fresh)
        }
        return (outcome.purgedIDs.count, outcome.freedBytes)
    }

    // Watches for the meeting app hanging up while we are still recording.
    private func startMeetingEndWatch() {
        autoStopTask?.cancel()
        let mode = UserDefaults.standard.string(forKey: "autoStopMode") ?? "ask"
        guard mode == "auto" || mode == "ask" else {
            autoStopTask = nil
            return
        }
        autoStopTask = Task { [weak self] in
            var sawMeetingApp = false
            var inactiveSince: ContinuousClock.Instant?
            while !Task.isCancelled {
                guard let self, self.recorder.isRecording else { return }
                if self.detector.meetingAppActive {
                    sawMeetingApp = true
                    inactiveSince = nil
                } else if sawMeetingApp {
                    if let since = inactiveSince {
                        if ContinuousClock.now - since > .seconds(45) {
                            await self.handleMeetingEnded()
                            return
                        }
                    } else {
                        inactiveSince = .now
                    }
                }
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
            }
        }
    }

    private func handleMeetingEnded() async {
        guard recorder.isRecording else { return }
        switch UserDefaults.standard.string(forKey: "autoStopMode") ?? "ask" {
        case "auto":
            await stopRecording()
            NotificationManager.shared.notify(
                title: "Recording stopped",
                body: "The meeting app hung up, so Grañipa stopped and is processing your notes.")
        case "ask":
            NotificationManager.shared.notifyMeetingEnded()
        default:
            break
        }
    }

    private func setupDetection() {
        NotificationManager.shared.setup()
        NotificationManager.recordHandler = { [weak self] in
            self?.startRecordingFromDetection()
        }
        NotificationManager.stopHandler = { [weak self] in
            Task { await self?.stopRecording() }
        }
        detector.onMeetingDetected = { [weak self] appName in
            guard let self, !self.recorder.isRecording else { return }
            NotificationManager.shared.notifyMeetingDetected(appName: appName)
        }
        let enabled = UserDefaults.standard.object(forKey: "meetingDetectionEnabled") as? Bool ?? true
        if enabled {
            detector.start()
        }
    }

    func startRecordingFromDetection() {
        guard !recorder.isBusy else { return }
        detector.dismiss()
        startRecording()
        NSApp.activate(ignoringOtherApps: true)
    }

    static func apiToken() -> String {
        let defaults = UserDefaults.standard
        if let token = defaults.string(forKey: "apiToken"), !token.isEmpty {
            return token
        }
        let token = (UUID().uuidString + UUID().uuidString)
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
        defaults.set(token, forKey: "apiToken")
        return token
    }

    func startServices(database db: AppDatabase) {
        startAPIServerIfEnabled(database: db)
        scheduleWebhookLoop()
    }

    private func startAPIServerIfEnabled(database db: AppDatabase) {
        let defaults = UserDefaults.standard
        let apiEnabled = defaults.object(forKey: "apiEnabled") as? Bool ?? false
        apiServerError = nil
        guard apiEnabled else { return }
        let port = APIServer.port(stored: defaults.integer(forKey: "apiPort"))
        let token = Self.apiToken()
        Task {
            do {
                try await apiServer.start(
                    port: port,
                    token: token,
                    database: db,
                    enhanceTrigger: { meetingID in
                        Task { @MainActor [weak self] in
                            await self?.enhance(meetingID: meetingID)
                        }
                    },
                    onFailure: { error in
                        Task { @MainActor [weak self] in
                            self?.reportAPIServerFailure(port: port, error: error)
                        }
                    })
            } catch {
                reportAPIServerFailure(port: port, error: error)
            }
        }
    }

    /// Demand-driven retry loop: zero idle wakeups when no enabled webhooks
    /// have pending deliveries.
    func scheduleWebhookLoop() {
        webhookLoop?.cancel()
        guard let db = database, webhooks.contains(where: \.enabled) else {
            webhookLoop = nil
            return
        }
        webhookLoop = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                guard let nextDate = try? db.nextPendingDeliveryDate() else {
                    try? db.pruneCompletedDeliveries()
                    return
                }
                let delay = nextDate.timeIntervalSinceNow
                if delay > 0.25 {
                    let waitSeconds = min(delay, 3_600)
                    try? await Task.sleep(
                        for: .seconds(waitSeconds),
                        tolerance: .seconds(min(5, max(0.5, waitSeconds * 0.1))))
                    guard !Task.isCancelled, self != nil else { return }
                }
                await WebhookService.deliverDue(database: db)
            }
        }
    }

    private func reportAPIServerFailure(port: UInt16, error: Error) {
        let message = "Local API couldn't start on port \(port): \(error.localizedDescription)"
        Logger(subsystem: "com.zertyn.granipa", category: "api").error("\(message, privacy: .public)")
        apiServerError = message
    }

    func restartAPIServer() {
        guard let db = database else { return }
        let previous = apiRestartTask
        apiRestartTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.apiServer.stop()
            self.startAPIServerIfEnabled(database: db)
        }
    }

    init(database: AppDatabase) {
        self.database = database
        processor = makeProcessor(database: database)
        meetings = (try? database.fetchMeetings()) ?? []
        templates = (try? database.fetchTemplates()) ?? []
    }

    func refreshMeetings() {
        guard let db = database else { return }
        do {
            meetings = try db.fetchMeetings()
        } catch {
            loadError = error.localizedDescription
        }
    }

    func createMeeting(title: String = "Untitled meeting", calendarEventID: String? = nil) {
        guard let db = database else { return }
        let language = UserDefaults.standard.string(forKey: "defaultLocale") ?? "auto"
        var meeting = Meeting.new(title: title, language: language)
        meeting.calendarEventID = calendarEventID
        meeting.folderID = selectedFolderID
        do {
            try db.save(meeting)
            meetings.insert(meeting, at: 0)
            if sidebarDestination == .dictation || sidebarDestination == .settings {
                sidebarDestination = .home
            }
            selectedMeetingID = meeting.id
        } catch {
            loadError = error.localizedDescription
        }
    }

    func startRecording(fromEvent event: CalendarMeeting) {
        createMeeting(title: event.title, calendarEventID: event.id)
        guard let id = selectedMeetingID else { return }
        startRecording(meetingID: id)
    }

    func update(_ meeting: Meeting) {
        guard let db = database else { return }
        do {
            try db.save(meeting)
            if let index = meetings.firstIndex(where: { $0.id == meeting.id }) {
                meetings[index] = meeting
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    func startRecording(meetingID: String? = nil) {
        #if DEBUG
        if V2FixtureRuntime.isActive { return }
        #endif
        guard database != nil else { return }
        guard recordingStartTask == nil, !recorder.isBusy else { return }
        let targetID: String
        let createdHere: Bool
        if let meetingID {
            // Its audio folder is fixed per meeting, so a second take would
            // overwrite the first recording.
            guard let existing = meetings.first(where: { $0.id == meetingID }),
                existing.audioMicPath == nil, existing.audioSystemPath == nil
            else { return }
            targetID = meetingID
            createdHere = false
        } else {
            let event = calendar.currentEvent()
            createMeeting(
                title: event?.title ?? "Untitled meeting",
                calendarEventID: event?.id)
            guard let id = selectedMeetingID else { return }
            targetID = id
            createdHere = true
        }
        newlyCreatedRecordingID = createdHere ? targetID : nil
        recordingStartTask = Task { [weak self] in
            await self?.activateRecording(targetID: targetID, createdHere: createdHere)
            self?.recordingStartTask = nil
            if self?.newlyCreatedRecordingID == targetID {
                self?.newlyCreatedRecordingID = nil
            }
        }
    }

    private func removeOrphanDraftMeeting(id: String) {
        guard let db = database,
            let current = meetings.first(where: { $0.id == id }),
            current.status == .ready,
            current.audioMicPath == nil,
            current.audioSystemPath == nil,
            current.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        try? db.deleteMeeting(id: id)
        meetings.removeAll { $0.id == id }
        if selectedMeetingID == id {
            selectedMeetingID = nil
        }
    }

    private func activateRecording(targetID: String, createdHere: Bool) async {
        guard meetings.contains(where: { $0.id == targetID }) else { return }
        earlierPassSegmentIDs = Set(
            (try? database?.fetchSegments(meetingID: targetID))?.map(\.id) ?? [])
        // Snapshot the live-ASR toggle once so toggling Settings mid-start can
        // never attach a coordinator to a session with fanOutChunks == false.
        let usesLiveASR = MeetingASRPolicy.usesLiveASR()
        do {
            let session = try await recorder.start(meetingID: targetID, fanOutChunks: usesLiveASR)
            // Re-fetch freshest meeting after async hardware startup so user
            // edits made while opening the mic/tap are never overwritten.
            guard var meeting = (try? database?.fetchMeeting(id: targetID))
                ?? meetings.first(where: { $0.id == targetID })
            else {
                _ = await recorder.stop()
                return
            }
            if usesLiveASR, let db = database {
                let coordinator = TranscriptionCoordinator(
                    meetingID: targetID,
                    language: meeting.language,
                    session: session,
                    database: db)
                coordinator.start()
                transcription = coordinator
            }
            meeting.status = .recording
            meeting.startedAt = .now
            // Linked now so a crash still leaves the row pointing at its audio folder.
            meeting.audioMicPath = session.micURL.path
            meeting.audioSystemPath = session.systemURL.path
            update(meeting)
            if sidebarDestination == .dictation || sidebarDestination == .settings {
                sidebarDestination = .home
            }
            selectedMeetingID = targetID
            startMeetingEndWatch()
            dictation.meetingIsRecording = true
            CaptionsOverlayController.shared.resetDismissed()
            if usesLiveASR, !dictation.phase.isActive {
                CaptionsOverlayController.shared.setVisible(true)
            }
            if let db = database, webhooks.contains(where: { $0.enabled && $0.subscribes(to: .meetingStarted) }) {
                let folder = folder(for: meeting)
                Task.detached(priority: .utility) { [weak self] in
                    WebhookService.enqueue(
                        event: .meetingStarted,
                        payload: MeetingStartedPayload(
                            timestamp: .now,
                            meeting: MeetingSummaryDTO(meeting, folder: folder)),
                        database: db)
                    await WebhookService.deliverDue(database: db)
                    await self?.scheduleWebhookLoop()
                }
            }
        } catch is CancellationError {
            if createdHere { removeOrphanDraftMeeting(id: targetID) }
        } catch {
            if createdHere { removeOrphanDraftMeeting(id: targetID) }
            loadError = error.localizedDescription
        }
    }

    func stopRecording() async {
        let earlierPass = earlierPassSegmentIDs
        guard let capture = await stopCapture() else { return }
        let id = capture.id
        let urls = capture.urls
        // Only attach the coordinator when it actually belongs to this meeting
        // (an earlier meeting's coordinator may still be draining).
        let live = transcription?.meetingID == id ? transcription : nil
        guard let processor, let meeting = capture.meeting else {
            if let live {
                await live.finishAndWait()
                releaseTranscription(live)
            }
            return
        }

        if let live {
            processor.submit(
                meetingID: id,
                source: .live { [weak self] in
                    await live.finishAndWait()
                    self?.releaseTranscription(live)
                    var failure: String?
                    if case .failed(let message) = live.phase { failure = message }
                    return .init(usedMuseForSystem: live.systemUsedMuse, failure: failure)
                },
                earlierPassIDs: earlierPass,
                onCancelQueued: { [weak self] in
                    Task { @MainActor [weak self] in
                        await live.finishAndWait()
                        self?.releaseTranscription(live)
                    }
                })
        } else {
            processor.submit(
                meetingID: id,
                source: .files(
                    micURL: urls.micURL, systemURL: urls.systemURL, language: meeting.language),
                earlierPassIDs: earlierPass)
        }
    }

    /// A recording started while `live` was draining owns a newer coordinator.
    private func releaseTranscription(_ live: TranscriptionCoordinator) {
        if transcription === live {
            transcription = nil
        }
    }

    /// Stops capture, closes the audio files and marks the meeting processing.
    /// Returns nil when nothing was captured (idle, or cancelled while starting).
    private func stopCapture() async -> (
        id: String, urls: (micURL: URL, systemURL: URL), meeting: Meeting?
    )? {
        autoStopTask?.cancel()
        autoStopTask = nil
        let wasStarting = recorder.isStarting && !recorder.isRecording
        recordingStartTask?.cancel()
        dictation.meetingIsRecording = false
        CaptionsOverlayController.shared.setVisible(false)
        guard let id = recorder.meetingID, let urls = await recorder.stop() else { return nil }
        if wasStarting {
            let dir = urls.micURL.deletingLastPathComponent()
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: dir)
            }
            if newlyCreatedRecordingID == id {
                newlyCreatedRecordingID = nil
                removeOrphanDraftMeeting(id: id)
            }
            return nil
        }
        // Re-fetch: the transcription coordinator may have written the detected
        // language while the array copy was stale.
        guard var meeting = try? database?.fetchMeeting(id: id) else { return (id, urls, nil) }
        meeting.status = .processing
        meeting.endedAt = .now
        meeting.audioMicPath = urls.micURL.path
        meeting.audioSystemPath = urls.systemURL.path
        update(meeting)
        return (id, urls, meeting)
    }

    /// Quit path: only waits for the audio files to close. The meeting stays
    /// `.processing`, which launch recovery processes again from its audio.
    func stopCaptureForQuit() async {
        _ = await stopCapture()
        // A Stop already in flight owns the session; let it finish closing the files.
        while recorder.isBusy {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    @discardableResult
    func enhance(meetingID: String) async -> MeetingProcessor.EnhanceOutcome? {
        await processor?.enhance(meetingID: meetingID)
    }

    /// Enhance buttons: say why nothing happened instead of staying silent.
    func enhanceNow(meetingID: String, options: NotesEnhanceOptions = .init()) async {
        switch await processor?.regenerateNotes(meetingID: meetingID, options: options) {
        case .nothingToEnhance:
            ToastController.shared.show("No transcript or notes to enhance", style: .warning)
        case .alreadyRunning:
            ToastController.shared.show("Notes are already being written")
        case .ran, .failed, nil:
            break
        }
    }

    func setMeetingTemplate(meetingID: String, templateID: String) {
        guard var current = (try? database?.fetchMeeting(id: meetingID))
            ?? meetings.first(where: { $0.id == meetingID })
        else { return }
        guard current.templateID != templateID else { return }
        current.templateID = templateID
        update(current)
    }

    func appendToMeetingNotes(meetingID: String, heading: String, markdown: String) {
        guard var current = (try? database?.fetchMeeting(id: meetingID))
            ?? meetings.first(where: { $0.id == meetingID })
        else { return }
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let cleanHeading = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        let block = cleanHeading.isEmpty ? body : "## \(cleanHeading)\n\n\(body)"
        let existing = current.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        current.notesMarkdown = existing.isEmpty ? block : "\(existing)\n\n---\n\n\(block)"
        update(current)
        ToastController.shared.show("Added to Notes")
    }

    func createNoteFromAsk(title: String, markdown: String) {
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var note = Meeting.new(
            title: cleanTitle.isEmpty ? "AI Brief" : String(cleanTitle.prefix(80)),
            language: UserDefaults.standard.string(forKey: "meetingLanguage") ?? "es-ES")
        note.folderID = selectedFolderID
        note.notesMarkdown = body
        guard let db = database else { return }
        do {
            try db.save(note)
            meetings.insert(note, at: 0)
            ToastController.shared.show("Saved as new note")
        } catch {
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func appendActionItems(_ newItems: [ActionItem], toMeetingID meetingID: String) -> Int {
        guard !newItems.isEmpty,
            var current = (try? database?.fetchMeeting(id: meetingID))
                ?? meetings.first(where: { $0.id == meetingID })
        else { return 0 }
        var items = ActionItem.decodeList(from: current.actionItemsJSON)
        var seen = Set(
            items.map {
                $0.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            })
        var added = 0
        for candidate in newItems {
            let key = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            items.append(candidate)
            added += 1
        }
        guard added > 0 else {
            ToastController.shared.show("Tasks already in Action Items")
            return 0
        }
        current.actionItemsJSON = ActionItem.encodeList(items)
        update(current)
        ToastController.shared.show(added == 1 ? "Added 1 action item" : "Added \(added) action items")
        return added
    }

    /// The meeting's recorded files when at least one is still on disk.
    nonisolated static func recordedAudioURLs(
        micPath: String?, systemPath: String?
    ) -> (micURL: URL, systemURL: URL)? {
        let fm = FileManager.default
        let micExists = micPath.map { fm.fileExists(atPath: $0) } ?? false
        let sysExists = systemPath.map { fm.fileExists(atPath: $0) } ?? false
        guard micExists || sysExists else { return nil }
        let micURL: URL
        let systemURL: URL
        if let micPath {
            micURL = URL(fileURLWithPath: micPath)
        } else if let systemPath {
            micURL = URL(fileURLWithPath: systemPath).deletingLastPathComponent()
                .appendingPathComponent("mic.m4a")
        } else {
            return nil
        }
        if let systemPath {
            systemURL = URL(fileURLWithPath: systemPath)
        } else {
            systemURL = micURL.deletingLastPathComponent().appendingPathComponent("system.m4a")
        }
        return (micURL, systemURL)
    }

    /// The meeting's recorded files when at least one is still on disk.
    func recordedAudio(of meeting: Meeting) -> (micURL: URL, systemURL: URL)? {
        Self.recordedAudioURLs(micPath: meeting.audioMicPath, systemPath: meeting.audioSystemPath)
    }

    func canTranscribeAgain(_ meeting: Meeting, hasAudio: Bool? = nil) -> Bool {
        let audioPresent = hasAudio ?? (recordedAudio(of: meeting) != nil)
        return MeetingReprocessing.canTranscribeAgain(
            status: meeting.status,
            isRecording: recorder.meetingID == meeting.id,
            isEnhancing: enhancingMeetingIDs.contains(meeting.id),
            hasAudio: audioPresent)
    }

    /// Replaces the transcript with a fresh one from the saved audio, then
    /// diarizes and enhances it like a just-stopped recording. Pass `language`
    /// (e.g. `"en-US"`, `"es-ES"`, or `"auto"`) to override a misdetected locale.
    func transcribeAgain(meetingID: String, language: String? = nil) async {
        guard let meeting = meetings.first(where: { $0.id == meetingID }),
            canTranscribeAgain(meeting)
        else { return }
        reprocessFromAudio(meetingID: meetingID, languageOverride: language)
    }

    private func reprocessFromAudio(meetingID: String, languageOverride: String? = nil) {
        guard let processor, var meeting = try? database?.fetchMeeting(id: meetingID),
            let urls = recordedAudio(of: meeting)
        else { return }
        if let languageOverride, !languageOverride.isEmpty {
            meeting.language = languageOverride
        }
        meeting.status = .processing
        update(meeting)
        processor.submit(
            meetingID: meetingID,
            source: .files(
                micURL: urls.micURL, systemURL: urls.systemURL, language: meeting.language))
    }

    private func reprocessFromAudioAndWait(meetingID: String) async {
        guard let processor, var meeting = try? database?.fetchMeeting(id: meetingID),
            let urls = recordedAudio(of: meeting)
        else { return }
        meeting.status = .processing
        update(meeting)
        await processor.process(
            meetingID: meetingID,
            source: .files(
                micURL: urls.micURL, systemURL: urls.systemURL, language: meeting.language))
    }

    func folder(for meeting: Meeting) -> Folder? {
        meeting.folderID.flatMap { id in folders.first { $0.id == id } }
    }

    func reveal(_ destination: SidebarDestination) {
        let next = AppNavigation.reveal(destination, currentFilter: homeLibraryFilter)
        sidebarDestination = next.destination
        homeLibraryFilter = next.filter
        selectedFolderID = nil
        selectedMeetingID = nil
        searchQuery = ""
    }

    func revealFolder(id: String) {
        sidebarDestination = AppNavigation.folderRevealDestination
        selectedFolderID = id
        selectedMeetingID = nil
        searchQuery = ""
    }

    private func performDB(_ operation: (AppDatabase) throws -> Void) {
        guard let db = database else { return }
        do {
            try operation(db)
        } catch {
            loadError = error.localizedDescription
        }
    }

    func createFolder(name: String, team: String?) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        performDB { db in
            let folder = Folder.new(name: name, team: team)
            try db.save(folder)
            folders = try db.fetchFolders()
            revealFolder(id: folder.id)
        }
    }

    func renameFolder(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var folder = folders.first(where: { $0.id == id }) else { return }
        folder.name = trimmed
        performDB { db in
            try db.save(folder)
            folders = try db.fetchFolders()
        }
    }

    func deleteFolder(id: String) {
        performDB { db in
            try db.deleteFolder(id: id)
            folders = try db.fetchFolders()
            if selectedFolderID == id { selectedFolderID = nil }
            refreshMeetings()
        }
    }

    func moveMeeting(meetingID: String, toFolder folderID: String?) {
        guard var meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        meeting.folderID = folderID
        update(meeting)
    }

    func toggleActionItem(meetingID: String, index: Int) {
        guard var meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        var items = ActionItem.decodeList(from: meeting.actionItemsJSON)
        guard items.indices.contains(index) else { return }
        items[index].done = !(items[index].done ?? false)
        meeting.actionItemsJSON = ActionItem.encodeList(items)
        update(meeting)
    }

    func saveWebhook(_ webhook: Webhook) {
        performDB { db in
            try db.save(webhook)
            webhooks = try db.fetchWebhooks()
            scheduleWebhookLoop()
        }
    }

    func deleteWebhook(id: String) {
        performDB { db in
            try db.deleteWebhook(id: id)
            webhooks = try db.fetchWebhooks()
            scheduleWebhookLoop()
        }
    }

    func saveTemplate(_ template: MeetingTemplate) {
        performDB { db in
            try db.save(template)
            templates = try db.fetchTemplates()
        }
    }

    func deleteTemplate(id: String) {
        performDB { db in
            try db.deleteTemplate(id: id)
            templates = try db.fetchTemplates()
        }
    }

    func deleteMeeting(id: String) {
        guard let db = database else { return }
        guard recorder.meetingID != id,
            processor?.isEnhancing(meetingID: id) != true,
            processor?.cancelQueued(meetingID: id) != false
        else {
            loadError = "This meeting is still recording or processing. Delete it once it's done."
            return
        }
        do {
            try EchoBleedFilter.removeBackups(
                meetingID: id, from: try AppPaths.transcriptBackupDirectory(create: false))
            try db.deleteMeeting(id: id)
            processor?.forgetMeeting(id: id)
            if let dir = try? AppPaths.audioDirectoryURL(meetingID: id) {
                Task.detached(priority: .utility) {
                    if FileManager.default.fileExists(atPath: dir.path) {
                        try? FileManager.default.removeItem(at: dir)
                    }
                }
            }
            meetings.removeAll { $0.id == id }
            if selectedMeetingID == id {
                selectedMeetingID = nil
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}
