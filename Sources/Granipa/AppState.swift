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
    @ObservationIgnored private var workspaceAPI: WorkspaceAPI?
    @ObservationIgnored private let apiServer = APIServer()
    @ObservationIgnored private var apiRestartTask: Task<Void, Never>?
    @ObservationIgnored private var webhookLoop: Task<Void, Never>?
    @ObservationIgnored private var clipboardMonitor: ClipboardMonitor?
    @ObservationIgnored private var autoStopTask: Task<Void, Never>?
    @ObservationIgnored private var recordingHUD: RecordingHUDPanel?
    @ObservationIgnored private var recordingStartTask: Task<Void, Never>?
    @ObservationIgnored private var newlyCreatedRecordingID: String?
    /// Segments the meeting already had when the current pass started.
    @ObservationIgnored private var earlierPassSegmentIDs: Set<String> = []
    private(set) var transcription: TranscriptionCoordinator?
    private(set) var processor: MeetingProcessor?
    let dictation = DictationController.shared
    private(set) var libraryRevision = 0
    /// Every list shows them by when they were held, the latest first. One
    /// prepared the day before moves up when its recording starts.
    var meetings: [Meeting] = [] {
        didSet {
            libraryRevision &+= 1
            if zip(meetings, meetings.dropFirst()).contains(where: { $0.heldAt < $1.heldAt }) {
                meetings.sort { $0.heldAt > $1.heldAt }
            }
        }
    }
    private(set) var personalTasks: [PersonalTask] = [] {
        didSet { libraryRevision &+= 1 }
    }
    @ObservationIgnored private var catalog = TaskCatalog()
    @ObservationIgnored private var catalogRevision = -1
    var taskCatalog: TaskCatalog {
        if catalogRevision != libraryRevision {
            catalog.update(meetings: meetings, personal: personalTasks)
            catalogRevision = libraryRevision
        }
        return catalog
    }
    var taskFilters = TaskFilters()
    var taskUndo: TaskUndo?
    @ObservationIgnored private var reviewCache: (library: Int, organizer: Int, interval: Int, review: TaskReview)?
    @ObservationIgnored private var checkedHistory: [String: String] = [:]
    private var historicalMentions: [String: [OrganizerState.FollowUp]] = [:] {
        didSet { organizerRevision &+= 1 }
    }
    private var historyScan: Task<Void, Never>?
    var checkingHistory: Bool { historyScan != nil }
    private(set) var historyCheckFailed = false

    // A read-only pass fills gaps in older libraries. Persisted organizer decisions,
    // including dismissals, always take precedence over this in-memory snapshot.
    func checkTaskHistory() async {
        guard OrganizerMode.current != .off else {
            historyScan?.cancel()
            checkedHistory.removeAll()
            if !historicalMentions.isEmpty { historicalMentions.removeAll() }
            historyCheckFailed = false
            return
        }
        if let historyScan {
            await historyScan.value
            return
        }
        guard let database, taskCatalog.openCount > 0 else { return }
        let history = meetings.filter { $0.isMeetingSource && $0.status == .ready &&
            organizerStates[$0.id]?.payload.scanned != true && checkedHistory[$0.id] != ($0.folderID ?? "") }
        guard !history.isEmpty else { return }
        historyCheckFailed = false
        // Home, Tasks and agent reads share one pass, even across a tab switch.
        let scan = Task {
            defer { historyScan = nil }
            await scanTaskHistory(history, database: database)
        }
        historyScan = scan
        await scan.value
    }

    private func scanTaskHistory(_ history: [Meeting], database: AppDatabase) async {
        let snapshot = organizerSnapshot
        do {
            let findings = try await TaskSupport.runDetached {
                var values: [String: [OrganizerState.FollowUp]] = [:]
                for meeting in history {
                    try Task.checkCancellation()
                    let segments = try database.fetchSegments(meetingID: meeting.id, finalOnly: true, includeWords: false)
                    values[meeting.id] = try snapshot.analyze(meeting, segments: segments, automatic: false).payload.followUps
                }
                return values
            }
            try Task.checkCancellation()
            guard OrganizerMode.current != .off else { return }
            let current = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
            var updated = historicalMentions
            for meeting in history where current[meeting.id] == meeting {
                checkedHistory[meeting.id] = meeting.folderID ?? ""
                if let matches = findings[meeting.id], !matches.isEmpty { updated[meeting.id] = matches }
                else { updated[meeting.id] = nil }
            }
            if updated != historicalMentions { historicalMentions = updated }
        } catch is CancellationError {
            return
        } catch { historyCheckFailed = true }
    }

    /// My tasks that are due, late or planned for today.
    var tasksDue: Int {
        let today = TaskDay(.now)
        return taskCatalog.entries.count {
            $0.owner == .mine && $0.task.done != true
                && ($0.task.inMyDay == true || $0.task.nextDay.map { $0 <= today } == true)
        }
    }

    func taskReview(today: TaskDay, interval: Int = TaskReview.interval) -> TaskReview {
        if let cache = reviewCache, cache.library == libraryRevision, cache.organizer == organizerRevision,
           cache.interval == interval, cache.review.today == today { return cache.review }
        let catalog = taskCatalog
        var latest: [TaskEntry.ID: TaskReview.Mention] = [:]
        for meeting in meetings where meeting.status == .ready {
            let state = organizerStates[meeting.id]?.payload
            let matches = state?.scanned == true ? state?.followUps : historicalMentions[meeting.id]
            for evidence in matches ?? [] where !evidence.generated {
                guard let row = catalog[evidence.id], evidence.matches(row), row.folderID == meeting.folderID,
                      meeting.heldAt > (row.task.addedAt ?? row.createdAt),
                      latest[row.id].map({ $0.date < meeting.heldAt }) ?? true else { continue }
                latest[row.id] = .init(meetingID: meeting.id, date: meeting.heldAt, evidence: evidence)
            }
        }
        let review = TaskReview(entries: catalog.entries, today: today, interval: interval, mentions: latest)
        reviewCache = (libraryRevision, organizerRevision, interval, review)
        return review
    }

    var noteIndex = NoteIndex()
    var organizerStates: [String: OrganizerState] = [:] {
        didSet { organizerRevision &+= 1 }
    }
    private(set) var organizerRevision = 0
    @ObservationIgnored private var reviewsCache: (library: Int, organizer: Int, values: [String: OrganizerState])?
    var organizerReviews: [String: OrganizerState] {
        if let reviewsCache, reviewsCache.library == libraryRevision, reviewsCache.organizer == organizerRevision {
            return reviewsCache.values
        }
        let reviews = activeOrganizerReviews()
        reviewsCache = (libraryRevision, organizerRevision, reviews)
        return reviews
    }
    var organizing = Set<String>()
    var notesSelection: String?
    var noteFilters = NoteFilters()
    var pendingEdits: Set<String> = []
    var unsavedNotes: [String: WorkspaceNote] = [:]
    var templates: [MeetingTemplate] = []
    var webhooks: [Webhook] = []
    var folders: [Folder] = [] {
        didSet { organizerRevision &+= 1 }
    }
    var selectedFolderID: String?
    var searchQuery = ""
    var selectedMeetingID: String?
    var sidebarDestination: SidebarDestination = .home
    var loadError: String?
    var notesAlert: String?
    /// A visible summary already displays its own failure.
    @ObservationIgnored var summaryOnScreen: String?
    /// One-shot target consumed by `MeetingDetailView` when opening a search hit or Ask citation.
    var pendingTranscriptJump: TranscriptJump?
    /// The setup problem first, followed by any other reasons from the same batch.
    private var providerIssues: [AIFailure] = []
    /// True once the user explicitly dismissed the current provider notice this session.
    var dismissedProviderIssue = false
    /// Current position in a sequential enhancement batch, nil when idle.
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
    /// Asked as soon as the Ask window opens.
    var pendingQuestion: String?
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

    /// What a recording that is not ready yet is waiting for.
    func processingTitle(for meetingID: String) -> String {
        Self.processingTitle(
            stage: processingStage(for: meetingID), running: processingMeetingID, meetingID: meetingID)
    }

    static func processingTitle(stage: MeetingProcessor.Stage?, running: String?, meetingID: String) -> String {
        if let stage { return stage.title }
        switch running {
        case meetingID: return "Finishing the transcript…"
        case nil: return OverviewPresentation.Busy.processing.title
        default: return "Waiting for another recording to finish…"
        }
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

    var homeProviderIssue: String? {
        guard sidebarDestination == .home, selectedMeeting == nil, !MeetingLibrary.isSearching(searchQuery),
            !dismissedProviderIssue, providerIssues.first?.providerID == LLMProviders.currentID
        else { return nil }
        return providerIssues.map(\.message).joined(separator: "\n\n")
    }

    /// A one-off choice in a meeting cannot set or clear the default AI's notice.
    func updateProviderStatus(_ providerID: String, _ kind: AIFailure.Kind?) {
        guard providerID == LLMProviders.currentID else { return }
        let failure = kind.map { AIFailure(providerID: providerID, kind: $0) }
        if let failure, !failure.needsSetup { return }
        healthCheckTask?.cancel()
        if providerIssues.first != failure { dismissedProviderIssue = false }
        providerIssues = failure.map { [$0] } ?? []
    }

    func refreshAIProviderHealth(force: Bool = false) {
        healthCheckTask?.cancel()
        let providerID = LLMProviders.currentID
        if providerIssues.first?.providerID != providerID { providerIssues = [] }
        healthCheckTask = Task(priority: .utility) { [weak self] in
            let status = await LLMProviders.checkHealth(providerID: providerID, useCache: !force)
            guard !Task.isCancelled, let self else { return }
            let current = LLMProviders.currentID
            guard current == providerID else { return }
            switch status {
            case .healthy:
                self.updateProviderStatus(providerID, nil)
            case .unavailable(let kind):
                self.updateProviderStatus(providerID, kind)
            case .unknown:
                // The executable exists, but this doesn't confirm a sign-in.
                if self.providerIssues.first?.kind == .missing { self.updateProviderStatus(providerID, nil) }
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
            var failures: [AIFailure] = []
            var seen = Set<AIFailure>()
            meetings: for (index, id) in ids.enumerated() {
                guard !Task.isCancelled else { break }
                self.batchEnhanceProgress = (current: index + 1, total: ids.count)
                let outcome = await self.enhance(meetingID: id)
                switch outcome {
                case .ran:
                    succeeded += 1
                case .failed(let failure):
                    if self.summaryOnScreen == id { seen.insert(failure) }
                    failures.append(failure)
                    if failure.needsSetup { break meetings }
                case .nothingToEnhance, .alreadyRunning, .cancelled, nil:
                    break
                }
            }
            if succeeded > 0 {
                let label = succeeded == 1 ? "Enhanced 1 meeting" : "Enhanced \(succeeded) meetings"
                ToastController.shared.show(label)
            }
            self.tellNotesFailures(failures.filter { seen.insert($0).inserted })
        }
    }

    private func tellNotesFailures(_ failures: [AIFailure]) {
        let visible = summaryOnScreen.flatMap { processor?.enhanceErrors[$0] }
        let untold = failures.filter { $0 != visible }
        guard !untold.isEmpty else { return }
        // On Home, keep all reasons together in the fixed setup notice.
        if homeProviderIssue != nil, let setup = providerIssues.first, untold.contains(setup),
            untold.allSatisfy({ $0.providerID == setup.providerID })
        {
            providerIssues = [setup] + untold.filter { $0 != setup }
        } else {
            notesAlert = untold.map(\.message).joined(separator: "\n\n")
        }
    }

    func cancelBatchEnhance() {
        // The task owns its slot until cancellation has reached the active CLI.
        // Otherwise its defer could clear the next batch's progress.
        batchEnhanceTask?.cancel()
    }

    func enhancementError(for meetingID: String) -> String? {
        processor?.enhanceErrors[meetingID].map { "Notes not written. " + $0.message }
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
            personalTasks = try db.fetchPersonalTasks()
            noteIndex = try db.fetchNoteIndex()
            organizerStates = try db.organizerStates()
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
            personalTasks = try db.fetchPersonalTasks()
            noteIndex = try db.fetchNoteIndex()
            organizerStates = try db.organizerStates()
            templates = try db.fetchTemplates()
            webhooks = try db.fetchWebhooks()
            folders = try db.fetchFolders()
            let rehearsal = V2FixtureRehearsal(scene: V2FixtureRuntime.scene(CommandLine.arguments) ?? .talking)
            try rehearsal.prepare(self)
            self.rehearsal = rehearsal
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Set only by an invented launch: plays its recordings.
    @ObservationIgnored var rehearsal: V2FixtureRehearsal?

    func rehearse(transcription coordinator: TranscriptionCoordinator?) { transcription = coordinator }
    #endif

    private func makeProcessor(database db: AppDatabase) -> MeetingProcessor {
        MeetingProcessor(
            database: db,
            host: .init(
                update: { [weak self] meeting in
                    guard let self else { throw CancellationError() }
                    try self.persist(meeting, in: db)
                },
                folder: { [weak self] in self?.folder(for: $0) },
                reportError: { [weak self] in self?.loadError = $0 },
                onWebhookEnqueued: { [weak self] in self?.scheduleWebhookLoop() },
                onProviderStatus: { [weak self] in self?.updateProviderStatus($0, $1) },
                onOrganize: { [weak self] id, complete in
                    guard let self, self.organizerStates[id] != nil else { return }
                    let mode = OrganizerMode.current
                    do {
                        try await self.organizeMeeting(id, mode: !complete && mode == .automatic ? .review : mode)
                    } catch is CancellationError {
                        return
                    } catch {
                        self.loadError = "Couldn’t organize this meeting. " + error.localizedDescription
                    }
                }),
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
        LogitechService.shared.start()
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
        // The keyboard belongs to whoever is at the Mac, not to a try-out.
        guard !Rehearsal.isActive else { return }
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

    static func newAPIToken() -> String {
        (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func apiToken() -> String {
        let defaults = UserDefaults.standard
        if let token = defaults.string(forKey: "apiToken"), !token.isEmpty {
            return token
        }
        let token = newAPIToken()
        defaults.set(token, forKey: "apiToken")
        return token
    }

    func startServices(database db: AppDatabase) {
        apiRestartTask = Task { [weak self] in await self?.startAPIServerIfEnabled(database: db) }
        scheduleWebhookLoop()
    }

    private func startAPIServerIfEnabled(database db: AppDatabase) async {
        let defaults = UserDefaults.standard
        let apiEnabled = defaults.object(forKey: "apiEnabled") as? Bool ?? false
        apiServerError = nil
        guard apiEnabled else { return }
        let port = APIServer.port(stored: defaults.integer(forKey: "apiPort"))
        let token = Self.apiToken()
        let access = WorkspaceAccess(rawValue: defaults.string(forKey: "workspaceAccess") ?? "") ?? .off
        let agentToken = access == .off ? nil : KeychainStore.get(account: KeychainStore.workspaceTokenAccount)
        let workspace = agentToken.map { _ in WorkspaceAPI(app: self, access: access) }
        workspaceAPI = workspace
        if access != .off && agentToken == nil {
            apiServerError = "Agent access needs a separate token. Check Keychain or create a token below."
        }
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
                workspace: workspace, workspaceToken: agentToken,
                onFailure: { error in
                    Task { @MainActor [weak self] in
                        self?.reportAPIServerFailure(port: port, error: error)
                    }
                })
        } catch {
            reportAPIServerFailure(port: port, error: error)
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
                if delay > 0 {
                    let waitSeconds = min(delay, 3_600)
                    try? await Task.sleep(
                        for: .seconds(waitSeconds),
                        tolerance: .seconds(min(5, max(0.5, waitSeconds * 0.1))))
                    guard !Task.isCancelled, self != nil else { return }
                }
                // Rescheduling a timer must not cancel a POST already in flight.
                await Task.detached(priority: .utility) {
                    await WebhookService.deliverDue(database: db)
                }.value
            }
        }
    }

    private func reportAPIServerFailure(port: UInt16, error: Error) {
        let message = "Local API couldn't start on port \(port): \(error.localizedDescription)"
        Logger(subsystem: "com.zertyn.granipa", category: "api").error("\(message, privacy: .public)")
        apiServerError = message
    }

    func restartAPIServer() {
        workspaceAPI?.revoke()
        workspaceAPI = nil
        guard let db = database else { return }
        let previous = apiRestartTask
        apiRestartTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            self.workspaceAPI?.revoke()
            self.workspaceAPI = nil
            await self.apiServer.stop()
            await self.startAPIServerIfEnabled(database: db)
        }
    }

    init(database: AppDatabase) {
        self.database = database
        processor = makeProcessor(database: database)
        meetings = (try? database.fetchMeetings()) ?? []
        personalTasks = (try? database.fetchPersonalTasks()) ?? []
        folders = (try? database.fetchFolders()) ?? []
        noteIndex = (try? database.fetchNoteIndex()) ?? NoteIndex()
        organizerStates = (try? database.organizerStates()) ?? [:]
        templates = (try? database.fetchTemplates()) ?? []
    }

    func refreshMeetings() {
        guard let db = database else { return }
        do {
            meetings = try db.fetchMeetings()
            personalTasks = try db.fetchPersonalTasks()
            noteIndex = try db.fetchNoteIndex()
            organizerStates = try db.organizerStates()
        } catch {
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func createMeeting(title: String = "Untitled meeting", calendarEventID: String? = nil,
                       recordingParticipants: [String]? = nil) -> String? {
        guard let db = database else { return nil }
        let language = UserDefaults.standard.string(forKey: "defaultLocale") ?? "auto"
        var meeting = Meeting.new(title: title, language: language)
        meeting.calendarEventID = calendarEventID
        meeting.folderID = selectedFolderID
        var state: OrganizerState?
        if let recordingParticipants, OrganizerMode.current != .off {
            state = OrganizerState(meetingID: meeting.id)
            state?.payload.people = recordingParticipants
            state?.payload.manuallyFiled = selectedFolderID != nil
        }
        do {
            try db.save(meeting, organization: state)
            if let state { organizerStates[meeting.id] = state }
            meetings.insert(meeting, at: 0)
            if sidebarDestination == .dictation || sidebarDestination == .settings {
                sidebarDestination = .home
            }
            selectedMeetingID = meeting.id
            return meeting.id
        } catch {
            loadError = error.localizedDescription
            return nil
        }
    }

    func persist(_ meeting: Meeting, in db: AppDatabase) throws {
        let index = meetings.firstIndex { $0.id == meeting.id }
        var organization: OrganizerState?
        if let index, meetings[index].folderID != meeting.folderID {
            organization = manualOrganization(for: meeting.id)
        }
        if meeting.status == .recording, organizerStates[meeting.id] == nil, OrganizerMode.current != .off {
            organization = OrganizerState(meetingID: meeting.id)
            organization?.payload.manuallyFiled = meeting.folderID != nil
        }
        if let index, meetings[index].notesMarkdown != meeting.notesMarkdown {
            var info = noteIndex.document(meeting).info
            info.updatedAt = .now
            try db.save(meeting, noteInfo: info, organization: organization)
            noteIndex.info[meeting.id] = info
        } else {
            try db.save(meeting, organization: organization)
        }
        if let organization { organizerStates[meeting.id] = organization }
        if let index { meetings[index] = meeting }
    }

    @discardableResult
    func update(_ meeting: Meeting) -> Bool {
        guard let db = database else { return false }
        do {
            try persist(meeting, in: db)
            return true
        } catch {
            loadError = error.localizedDescription
            return false
        }
    }

    func startRecording(meetingID: String? = nil, fromEvent selectedEvent: CalendarMeeting? = nil) {
        #if DEBUG
        if V2FixtureRuntime.isActive {
            rehearsal?.record(in: self, meetingID: meetingID)
            return
        }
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
            let event = selectedEvent ?? calendar.currentEvent()
            guard let id = createMeeting(
                title: event?.title ?? "Untitled meeting", calendarEventID: event?.id,
                recordingParticipants: event?.participants ?? [])
            else { return }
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
            current.actionItemsJSON == nil,
            current.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        try? db.deleteMeeting(id: id)
        organizerStates[id] = nil
        meetings.removeAll { $0.id == id }
        if selectedMeetingID == id {
            selectedMeetingID = nil
        }
    }

    private func activateRecording(targetID: String, createdHere: Bool) async {
        guard meetings.contains(where: { $0.id == targetID }) else { return }
        earlierPassSegmentIDs = (try? database?.segmentIDs(meetingID: targetID)) ?? []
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
            let linked = update(meeting)
            if sidebarDestination == .dictation || sidebarDestination == .settings {
                sidebarDestination = .home
            }
            selectedMeetingID = targetID
            startMeetingEndWatch()
            dictation.meetingIsRecording = true
            showRecordingHUD()
            CaptionsOverlayController.shared.resetDismissed()
            if usesLiveASR, !dictation.phase.isActive {
                CaptionsOverlayController.shared.setVisible(true)
            }
            if linked, let db = database, webhooks.contains(where: { $0.enabled && $0.subscribes(to: .meetingStarted) }) {
                let folder = folder(for: meeting)
                Task.detached(priority: .utility) { [weak self] in
                    WebhookService.enqueue(
                        event: .meetingStarted,
                        payload: MeetingStartedPayload(
                            timestamp: .now,
                            meeting: MeetingSummaryDTO(meeting, folder: folder)),
                        database: db)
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

    func showRecordingHUD() {
        guard recorder.isRecording, !recorder.isStopping, let startedAt = recorder.startedAt,
              let id = recorder.meetingID else { return }
        if recordingHUD == nil {
            recordingHUD = RecordingHUDPanel(app: self, meetingID: id, startedAt: startedAt)
        }
        recordingHUD?.orderFrontRegardless()
    }

    func hideRecordingHUD() {
        recordingHUD?.endRecording()
        recordingHUD = nil
    }

    func stopRecording() async {
        #if DEBUG
        if let rehearsal { return rehearsal.stop(in: self) }
        #endif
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
        // All Stop paths, including quit and automatic stops, converge here.
        // Detach the HUD before the recorder clears its state or a job starts.
        hideRecordingHUD()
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
        guard var meeting = try? database?.fetchMeeting(id: id) else {
            loadError = "Couldn’t load the meeting after recording. Audio folder: \(urls.micURL.deletingLastPathComponent().path)"
            return (id, urls, nil)
        }
        meeting.status = .processing
        meeting.endedAt = .now
        meeting.audioMicPath = urls.micURL.path
        meeting.audioSystemPath = urls.systemURL.path
        guard update(meeting) else { return (id, urls, nil) }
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
        case .failed(let failure):
            tellNotesFailures([failure])
        case .ran, .cancelled, nil:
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
        if update(current) { ToastController.shared.show("Added to Notes") }
    }

    func createNoteFromAsk(title: String, markdown: String, sources: Set<String> = []) {
        let body = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let meetings = self.meetings.filter { sources.contains($0.id) && $0.isMeetingSource }
        let projects = Set(meetings.map(\.folderID))
        let note = WorkspaceNote(
            title: cleanTitle.isEmpty ? "AI Brief" : String(cleanTitle.prefix(80)), markdown: body,
            projectID: selectedFolderID ?? (projects.count == 1 ? projects.first ?? nil : nil),
            info: NoteInfo(id: UUID().uuidString, updatedAt: .now), meetingIDs: Set(meetings.map(\.id)))
        do {
            try storeNote(note, previous: nil)
            ToastController.shared.show("Saved as new note")
        } catch {
            loadError = error.localizedDescription
        }
    }

    @discardableResult
    func appendActionItems(_ newItems: [ActionItem], toMeetingID meetingID: String) -> Int {
        guard !newItems.isEmpty else { return 0 }
        do {
            var added = 0
            try changeMeetingTasks(meetingID) { tasks in
                added = PlannedTask.append(newItems, to: &tasks, includingDeleted: true)
            }
            if added == 0 {
                ToastController.shared.show("Tasks already in Action Items")
            } else {
                ToastController.shared.show(added == 1 ? "Added 1 action item" : "Added \(added) action items")
            }
            return added
        } catch {
            loadError = error.localizedDescription
            return 0
        }
    }

    private func changeMeetingTasks(_ id: String, confirmation: OrganizerConfirmation? = nil, edit: (inout [PlannedTask]) throws -> Void) throws {
        guard let database, let index = meetings.firstIndex(where: { $0.id == id })
        else { throw TaskEditError.changed }
        let stored = try database.editTasks(meetingID: id, confirmation: confirmation) { old in
            var items = old
            try edit(&items)
            return items
        }
        meetings[index] = stored
    }

    @discardableResult
    func saveTask(_ task: PlannedTask, replacing entry: TaskEntry? = nil, meetingID: String? = nil,
                  projectID: String? = nil, confirmation: OrganizerConfirmation? = nil) throws -> TaskEntry.ID {
        guard let database else { throw TaskEditError.changed }
        guard !task.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw TaskEditError.empty }
        var task = task
        if let entry {
            if task.text != entry.task.text {
                task.reviewedOn = nil
                task.addedAt = .now
            }
            if task.text != entry.task.text || task.owner != entry.task.owner { task.reviewWith = nil }
            switch entry.id {
            case .meeting(let id, let index):
                try changeMeetingTasks(id, confirmation: confirmation) { items in
                    guard items.indices.contains(index), items[index] == entry.task
                    else { throw TaskEditError.changed }
                    var edited = task
                    if edited.action.text != entry.task.text || edited.owner != entry.task.owner {
                        edited.original = entry.task.original ?? entry.task.action
                    }
                    items[index] = edited
                }
            case .personal(let id):
                guard let index = personalTasks.firstIndex(where: { $0.id == id }),
                    personalTasks[index].content == entry.task,
                    personalTasks[index].folderID == entry.folderID else { throw TaskEditError.changed }
                var updated = personalTasks[index]
                updated.content = task
                if let projectID { updated.folderID = projectID.isEmpty ? nil : projectID }
                try database.save(updated, confirmation: confirmation)
                personalTasks[index] = updated
            }
            return entry.id
        } else if let meetingID {
            var index = 0
            task.addedAt = .now
            try changeMeetingTasks(meetingID) { items in
                index = items.count
                items.append(task)
            }
            return .meeting(meetingID, index)
        } else {
            let item = PersonalTask(id: UUID().uuidString, createdAt: .now, content: task,
                                    folderID: projectID == "" ? nil : projectID)
            try database.save(item)
            personalTasks.insert(item, at: 0)
            return .personal(item.id)
        }
    }

    /// Changes several tasks at once and keeps how to undo it.
    @discardableResult
    func editTasks(_ entries: [TaskEntry], verb: String, change: (inout PlannedTask) -> Void) -> Bool {
        let changes = entries.compactMap { entry -> TaskChange? in
            var task = entry.task
            change(&task)
            guard task != entry.task else { return nil }
            if task.owner != entry.task.owner {
                task.reviewWith = nil
                if entry.meetingID != nil { task.original = entry.task.original ?? entry.task.action }
            }
            return TaskChange(id: entry.id, old: entry.task, new: task)
        }
        guard !changes.isEmpty else { return true }
        guard replaceTasks(changes) else { return false }
        taskUndo = TaskUndo(message: "\(changes.count) \(changes.count == 1 ? "task" : "tasks") \(verb).", changes: changes)
        return true
    }

    func undoTasks() {
        guard let undo = taskUndo else { return }
        if replaceTasks(undo.changes.map { TaskChange(id: $0.id, old: $0.new, new: $0.old) }) { taskUndo = nil }
    }

    private func replaceTasks(_ changes: [TaskChange]) -> Bool {
        do {
            guard let database else { throw TaskEditError.changed }
            var personal = personalTasks
            var edited: [PersonalTask] = []
            for change in changes {
                guard case .personal(let id) = change.id else { continue }
                guard let index = personal.firstIndex(where: { $0.id == id }), personal[index].content == change.old
                else { throw TaskEditError.changed }
                personal[index].content = change.new
                edited.append(personal[index])
            }
            let stored = Dictionary(uniqueKeysWithValues: try database.replaceTasks(changes, personal: edited).map { ($0.id, $0) })
            if !edited.isEmpty { personalTasks = personal }
            if !stored.isEmpty { meetings = meetings.map { stored[$0.id] ?? $0 } }
            return true
        } catch {
            loadError = error.localizedDescription
            return false
        }
    }

    func editTask(_ entry: TaskEntry, change: (inout PlannedTask) -> Void) {
        do {
            // Quick actions change only their own field. A second tap can reach
            // us before the first one has moved the row to its new section.
            guard let current = taskCatalog[entry.id], current.folderID == entry.folderID,
                  current.task.action == entry.task.action, current.task.original == entry.task.original
            else { throw TaskEditError.changed }
            var edited = current.task
            change(&edited)
            try saveTask(edited, replacing: current)
        } catch {
            loadError = error.localizedDescription
        }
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
        guard update(meeting) else { return }
        #if DEBUG
        if let rehearsal {
            rehearsal.transcribe(meeting, in: self)
            return
        }
        #endif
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
        guard update(meeting) else { return }
        await processor.process(
            meetingID: meetingID,
            source: .files(
                micURL: urls.micURL, systemURL: urls.systemURL, language: meeting.language))
    }

    func folder(for meeting: Meeting) -> Folder? {
        meeting.folderID.flatMap { id in folders.first { $0.id == id } }
    }

    func reveal(_ destination: SidebarDestination) {
        sidebarDestination = destination
        selectedFolderID = nil
        selectedMeetingID = nil
        searchQuery = ""
    }

    /// Opens Ask, already asking the question or whatever is in the search field.
    func askAcrossMeetings(_ question: String? = nil) {
        let query = (question ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        pendingQuestion = query.isEmpty ? nil : query
        showGlobalAsk = true
    }

    func revealFolder(id: String) {
        sidebarDestination = .home
        selectedFolderID = id
        selectedMeetingID = nil
        searchQuery = ""
    }

    func showProjectNotes(_ id: String) {
        reveal(.notes)
        notesSelection = nil
        noteFilters = NoteFilters(projectID: id)
    }

    func showProjectTasks(_ id: String?, scope: TaskScope = .open) {
        reveal(.tasks)
        taskFilters = TaskFilters(scope: scope, folderID: id)
    }

    func openSource(_ id: String) {
        if let source = meetings.first(where: { $0.id == id }), !source.isMeetingSource, noteIndex.contains(source) {
            openNote(id)
        } else {
            selectedMeetingID = id
        }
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
            try saveProject(folder)
            revealFolder(id: folder.id)
        }
    }

    func renameFolder(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var folder = folders.first(where: { $0.id == id }) else { return }
        folder.name = trimmed
        performDB { db in
            try saveProject(folder)
        }
    }

    func deleteFolder(id: String) {
        performDB { db in
            try db.deleteFolder(id: id)
            folders = try db.fetchFolders()
            if selectedFolderID == id { selectedFolderID = nil }
            if taskFilters.folderID == id { taskFilters.folderID = nil }
            if noteFilters.projectID == id { noteFilters.projectID = nil }
            refreshMeetings()
        }
    }

    func moveMeeting(meetingID: String, toFolder folderID: String?) {
        guard var meeting = meetings.first(where: { $0.id == meetingID }) else { return }
        meeting.folderID = folderID
        update(meeting)
    }

    func toggleActionItem(meetingID: String, index: Int) {
        do {
            try changeMeetingTasks(meetingID) { items in
                guard items.indices.contains(index) else { throw TaskEditError.changed }
                items[index].toggle()
            }
        } catch {
            loadError = error.localizedDescription
        }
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
            noteIndex.remove(id)
            organizerStates[id] = nil
            pendingEdits.remove(id)
            unsavedNotes[id] = nil
            if notesSelection == id { notesSelection = nil }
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
