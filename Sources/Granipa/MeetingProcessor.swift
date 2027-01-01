import Foundation
import Observation
import os

/// Post-recording pipeline: transcript (from the recorded files, or the live
/// coordinator draining) → diarize → enhance → ready status and webhooks.
/// Jobs run one at a time in submission order, like the analyzers they drive.
@MainActor
@Observable
final class MeetingProcessor {
    /// What the pipeline needs back from the app: store writes go through
    /// `update` so the in-memory meeting list stays in sync.
    struct Host {
        var update: @MainActor (Meeting) throws -> Void
        var folder: @MainActor (Meeting) -> Folder?
        var reportError: @MainActor (String) -> Void
        var onWebhookEnqueued: @MainActor @Sendable () -> Void = {}
        var onAuthStatusChanged: @MainActor @Sendable (String?) -> Void = { _ in }
        var onOrganize: @MainActor (String, Bool) async -> Void = { _, _ in }
    }

    enum Source {
        /// Replaces each channel's transcript with one made from its file,
        /// once that channel's analysis succeeded.
        case files(micURL: URL, systemURL: URL, language: String)
        /// Waits for the live coordinator to finish.
        case live(drain: @MainActor () async -> LiveResult)
    }

    struct LiveResult {
        /// Muse transcribed (and diarized) the system channel.
        var usedMuseForSystem: Bool
        /// Why live transcription failed, if it did (e.g. lines not saved).
        var failure: String?
    }

    enum EnhanceOutcome: Equatable {
        case ran
        case nothingToEnhance
        case alreadyRunning
        case failed(String)
    }

    enum Stage: Equatable, Sendable {
        case transcribingAudio
        case transcribingCall
        case identifyingSpeakers
        case writingNotes
        case organizing

        var title: String {
            switch self {
            case .transcribingAudio: "Transcribing your audio…"
            case .transcribingCall: "Transcribing the call…"
            case .identifyingSpeakers: "Identifying speakers…"
            case .writingNotes: "Writing notes…"
            case .organizing: "Organizing meeting…"
            }
        }
    }

    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "transcription")
    private static let llmLog = Logger(subsystem: "com.zertyn.granipa", category: "llm")

    private(set) var processingMeetingID: String?
    private(set) var enhancingMeetingIDs: Set<String> = []
    /// Step of the running job (`processingMeetingID`); nil while a live
    /// coordinator drains.
    private(set) var stage: Stage?
    /// Per-channel transcription progress (`0...1`) when transcribing audio files.
    private(set) var stageProgress: Double?
    /// Wall clock when the current active job or enhancement started (for live elapsed timers).
    private(set) var workStartedAt: [String: Date] = [:]
    /// Human-readable provider/model label for an active enhancement job.
    private(set) var activeEnhanceLabels: [String: String] = [:]
    /// Last enhancement failure per meeting, kept for this session only. The
    /// meeting shows it; whoever asks from elsewhere has to say it there.
    private(set) var enhanceErrors: [String: String] = [:]
    /// Bumped when a meeting's stored transcript is rewritten outside a
    /// status change, so an open detail view reloads it.
    private(set) var transcriptRevisions: [String: Int] = [:]

    @ObservationIgnored private let database: AppDatabase
    @ObservationIgnored private let host: Host
    /// Where the speaker-bleed cleanup saves the mic transcript it rewrites;
    /// the argument says whether to create the directory.
    @ObservationIgnored private let transcriptBackups: @Sendable (Bool) throws -> URL?
    @ObservationIgnored private var pendingEnhancedWebhooks = Set<String>()
    @ObservationIgnored private var jobs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var queuedCleanups: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var enhanceTasks: [String: Task<EnhanceOutcome, Never>] = [:]

    init(
        database: AppDatabase, host: Host,
        transcriptBackups: @escaping @Sendable (Bool) throws -> URL? = { _ in nil }
    ) {
        self.database = database
        self.host = host
        self.transcriptBackups = transcriptBackups
    }

    /// Submits a pipeline job to run at `.utility` priority without awaiting
    /// it from a user-interactive caller (awaiting from UI tasks escalates
    /// minutes of ASR and diarization onto performance cores).
    /// `earlierPassIDs` are the segments the meeting had before this
    /// recording; the speaker-bleed cleanup never compares them.
    func submit(
        meetingID id: String,
        source: Source,
        earlierPassIDs: Set<String> = [],
        onCancelQueued: (@MainActor () -> Void)? = nil
    ) {
        _ = enqueueJob(
            meetingID: id, source: source, earlierPassIDs: earlierPassIDs,
            onCancelQueued: onCancelQueued)
    }

    func process(
        meetingID id: String,
        source: Source,
        earlierPassIDs: Set<String> = [],
        onCancelQueued: (@MainActor () -> Void)? = nil
    ) async {
        guard let job = enqueueJob(
            meetingID: id, source: source, earlierPassIDs: earlierPassIDs,
            onCancelQueued: onCancelQueued)
        else { return }
        await job.value
    }

    private func enqueueJob(
        meetingID id: String,
        source: Source,
        earlierPassIDs: Set<String>,
        onCancelQueued: (@MainActor () -> Void)?
    ) -> Task<Void, Never>? {
        guard jobs[id] == nil else { return nil }
        let previous = tail
        if let onCancelQueued {
            queuedCleanups[id] = onCancelQueued
        }
        let job = Task.detached(priority: .utility) { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.run(meetingID: id, source: source, earlierPassIDs: earlierPassIDs)
        }
        jobs[id] = job
        tail = job
        Task.detached(priority: .utility) { [weak self] in
            await job.value
            await self?.clearJob(id: id, task: job)
        }
        return job
    }

    private func clearJob(id: String, task: Task<Void, Never>) {
        if jobs[id] == task {
            jobs[id] = nil
            queuedCleanups[id] = nil
        }
        if tail == task {
            tail = nil
        }
    }

    /// Drops a job still waiting for its turn. The running job is never
    /// interrupted (analyzers and the LLM CLI do not stop cleanly), so this
    /// returns false for it.
    func cancelQueued(meetingID id: String) -> Bool {
        guard let job = jobs[id] else { return true }
        guard processingMeetingID != id else { return false }
        job.cancel()
        jobs[id] = nil
        if let cleanup = queuedCleanups.removeValue(forKey: id) {
            cleanup()
        }
        return true
    }

    func isEnhancing(meetingID id: String) -> Bool {
        enhanceTasks[id] != nil
    }

    /// Cancels an in-flight AI notes CLI subprocess for `id` immediately.
    func cancelEnhancement(meetingID id: String) {
        enhanceTasks[id]?.cancel()
        enhanceTasks[id] = nil
        enhancingMeetingIDs.remove(id)
        activeEnhanceLabels.removeValue(forKey: id)
        if processingMeetingID != id {
            workStartedAt.removeValue(forKey: id)
        }
    }

    func forgetMeeting(id: String) {
        enhanceErrors.removeValue(forKey: id)
        enhanceTasks[id]?.cancel()
        enhanceTasks[id] = nil
        enhancingMeetingIDs.remove(id)
        activeEnhanceLabels.removeValue(forKey: id)
        if processingMeetingID != id {
            workStartedAt.removeValue(forKey: id)
        }
    }

    #if DEBUG
    /// An invented recording has nothing to transcribe: the step is set by hand.
    /// Nil ends it.
    func rehearse(_ stage: Stage?, progress: Double? = nil, meetingID id: String?) {
        if processingMeetingID != id { workStartedAt = id.map { [$0: .now] } ?? [:] }
        processingMeetingID = id
        self.stage = stage
        stageProgress = progress
    }
    #endif

    private enum TranscriptionStatus {
        case succeeded
        case partialFailure
        case totalFailure
    }

    private func run(meetingID id: String, source: Source, earlierPassIDs: Set<String>) async {
        queuedCleanups.removeValue(forKey: id)
        processingMeetingID = id
        workStartedAt[id] = .now
        defer {
            if processingMeetingID == id {
                processingMeetingID = nil
                stage = nil
                workStartedAt.removeValue(forKey: id)
                stageProgress = nil
            }
        }
        let transcriptionStatus: TranscriptionStatus
        var preparation: DiarizationService.Preparation?
        var skipLocalDiarize = false
        switch source {
        case .live(let drain):
            let result = await drain()
            // The open transcript reloaded when live ASR detached; the drained
            // tail landed afterwards.
            transcriptRevisions[id, default: 0] += 1
            skipLocalDiarize = result.usedMuseForSystem
            transcriptionStatus = result.failure != nil ? .partialFailure : .succeeded
            if let failure = result.failure {
                Self.log.error(
                    "live transcription failed for \(id, privacy: .public): \(failure, privacy: .public)")
            }
        case .files(let micURL, let systemURL, let language):
            preparation = DiarizationService.prepareDuringTranscription(systemURL: systemURL)
            transcriptionStatus = await transcribe(
                meetingID: id, micURL: micURL, systemURL: systemURL, language: language)
        }
        let transcriptionFailed = transcriptionStatus != .succeeded
        if transcriptionFailed {
            ToastController.shared.show(
                "Transcription failed — your audio was saved", style: .warning)
        }
        let enhanced: EnhanceOutcome
        if transcriptionStatus == .totalFailure {
            // Do not overwrite existing notes or burn LLM/CoreML work when
            // file transcription failed before updating any channel.
            preparation?.cancel()
            enhanced = .nothingToEnhance
        } else {
            await cleanSpeakerBleed(
                meetingID: id, allowCoarseTiming: false, earlierPassIDs: earlierPassIDs)
            stage = .identifyingSpeakers
            stageProgress = nil
            await diarize(
                meetingID: id, skipLocalDiarize: skipLocalDiarize, earlierPassIDs: earlierPassIDs,
                preparation: preparation)
            preparation?.cancel()
            preparation = nil
            stage = .writingNotes
            stageProgress = nil
            // A request that started before this job must not stand in for the
            // pipeline's pass: it read the transcript before diarization.
            if let running = enhanceTasks[id] {
                _ = await running.value
            }
            enhanced = await runEnhance(meetingID: id)
            stage = .organizing
            await host.onOrganize(id, !transcriptionFailed)
            if pendingEnhancedWebhooks.remove(id) != nil { enqueueEnhancedWebhook(id) }
        }
        if let finishedMeeting = finish(meetingID: id) {
            let notice = Self.completionNotice(
                title: finishedMeeting.title,
                transcriptionFailed: transcriptionFailed,
                enhancement: enhanced)
            NotificationManager.shared.notify(title: notice.title, body: notice.body)
        }
    }

    /// Returns transcription outcome (a failed channel keeps its old segments).
    private func transcribe(
        meetingID id: String, micURL: URL, systemURL: URL, language: String
    ) async -> TranscriptionStatus {
        stage = .transcribingAudio
        stageProgress = 0
        let db = database
        let vocabulary = Glossary.current()
        let result = await Task.detached(priority: .utility) {
            await FileMeetingTranscriber.transcribe(
                micURL: micURL,
                systemURL: systemURL,
                meetingID: id,
                language: language,
                database: db,
                onChannel: { channel in
                    await self.setStage(channel == .mic ? .transcribingAudio : .transcribingCall)
                },
                onProgress: { _, fraction in
                    await self.setProgress(fraction)
                },
                vocabulary: vocabulary)
        }.value
        stageProgress = nil
        if let detected = result.language {
            saveLanguage(detected, meetingID: id)
        }
        guard case .failed(let failure) = result.outcome else { return .succeeded }
        // The underlying error is logged at the catch site in FileMeetingTranscriber.
        Self.log.error(
            "post-meeting transcription failed for \(id, privacy: .public): \(failure.logDescription, privacy: .public)"
        )
        switch failure {
        case .modelInstall:
            return .totalFailure
        case .channels(let failed, _):
            let micExists = FileManager.default.isReadableFile(atPath: micURL.path)
                && ((try? FileManager.default.attributesOfItem(atPath: micURL.path)[.size] as? NSNumber)?.int64Value ?? 0) > 2048
            let sysExists = FileManager.default.isReadableFile(atPath: systemURL.path)
                && ((try? FileManager.default.attributesOfItem(atPath: systemURL.path)[.size] as? NSNumber)?.int64Value ?? 0) > 2048
            let expected = (micExists ? 1 : 0) + (sysExists ? 1 : 0)
            return failed.count >= max(1, expected) ? .totalFailure : .partialFailure
        }
    }

    /// On the main actor, with no suspension between the read and the write,
    /// so no other in-app edit of the meeting can be lost in between.
    private func saveLanguage(_ language: String, meetingID id: String) {
        guard var meeting = try? database.fetchMeeting(id: id), meeting.language != language
        else { return }
        meeting.language = language
        do {
            try host.update(meeting)
        } catch {
            host.reportError(error.localizedDescription)
        }
    }

    private func setStage(_ next: Stage) {
        stage = next
        stageProgress = 0
    }

    private func setProgress(_ fraction: Double) {
        guard fraction.isFinite else { return }
        stageProgress = min(1, max(0, fraction))
    }

    /// What the user is told when a meeting finishes processing.
    static func completionNotice(
        title: String,
        transcriptionFailed: Bool,
        enhancement: EnhanceOutcome
    ) -> (title: String, body: String) {
        if transcriptionFailed {
            return (
                "Transcription failed",
                "\(title): your audio was saved. Open the meeting and choose Transcribe again.")
        }
        switch enhancement {
        case .ran:
            return ("Notes ready", title)
        case .failed(let message):
            return ("Notes not written", "\(title): \(message)")
        case .nothingToEnhance:
            return ("Recording processed", "\(title): no speech or notes to write up.")
        case .alreadyRunning:
            return ("Recording processed", title)
        }
    }

    private func diarize(
        meetingID: String, skipLocalDiarize: Bool, earlierPassIDs: Set<String>,
        preparation: DiarizationService.Preparation?
    ) async {
        let db = database
        let defaults = UserDefaults.standard
        let diarizationEnabled = defaults.object(forKey: "diarizationEnabled") as? Bool ?? true
        let inferNames = defaults.object(forKey: "inferSpeakerNames") as? Bool ?? true
        let providerID = LLMProviders.currentID

        if skipLocalDiarize {
            if inferNames {
                await Task.detached(priority: .utility) {
                    do {
                        try await DiarizationService.inferNames(
                            meetingID: meetingID, database: db, providerID: providerID)
                    } catch {
                        Logger(subsystem: "com.zertyn.granipa", category: "diarization")
                            .error("name inference failed: \(DiarizationService.errorKind(error), privacy: .public)")
                    }
                }.value
            }
        } else if diarizationEnabled, let meeting = try? db.fetchMeeting(id: meetingID) {
            let audioSystemPath = meeting.audioSystemPath
            await Task.detached(priority: .utility) {
                // DiarizationService returns before prepareModels when there are
                // no final system segments, so a failed transcription with zero
                // segments is already a cheap no-op here.
                do {
                    try await DiarizationService.diarize(
                        meetingID: meetingID,
                        audioSystemPath: audioSystemPath,
                        database: db,
                        nameInferenceProviderID: inferNames ? providerID : nil,
                        earlierPassIDs: earlierPassIDs, preparation: preparation)
                } catch {
                    // Best-effort: segments keep their "Them" label, but leave evidence.
                    Logger(subsystem: "com.zertyn.granipa", category: "diarization")
                        .error("diarization failed: \(DiarizationService.errorKind(error), privacy: .public)")
                }
            }.value
        }
    }

    private func cleanSpeakerBleed(
        meetingID: String, allowCoarseTiming: Bool, earlierPassIDs: Set<String> = []
    ) async {
        let db = database
        let backups = transcriptBackups
        do {
            // Fetch, backup write and rewrite stay off the main actor.
            let rewritten = try await Task.detached(priority: .utility) {
                try EchoBleedFilter.apply(
                    meetingID: meetingID, database: db, backupDirectory: try backups(true),
                    allowCoarseTiming: allowCoarseTiming, earlierPassIDs: earlierPassIDs)
            }.value
            if rewritten { transcriptRevisions[meetingID, default: 0] += 1 }
        } catch {
            Self.log.error(
                "speaker-bleed cleanup failed for \(meetingID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
        // deleteMeeting runs on the main actor, so once the pass is awaited
        // a delete that raced it is visible here.
        do {
            try EchoBleedFilter.removeOrphanedBackups(
                meetingID: meetingID, database: db, backupDirectory: try backups(false))
        } catch {
            Self.log.error(
                "bleed backup sweep failed for \(meetingID, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    /// While recording or processing, finals are still being saved and the
    /// pipeline rewrites the transcript itself; until it settles the meeting,
    /// a manual cleanup is skipped.
    nonisolated static func canRewriteTranscript(status: MeetingStatus?) -> Bool {
        status == .ready
    }

    /// Marks the meeting ready and announces it with its final transcript.
    @discardableResult
    private func finish(meetingID: String) -> Meeting? {
        let db = database
        let finished: Meeting
        do {
            guard var current = try db.fetchMeeting(id: meetingID) else { return nil }
            current.status = .ready
            try host.update(current)
            finished = current
        } catch {
            host.reportError("Couldn’t finish saving the meeting. \(error.localizedDescription)")
            return nil
        }

        let hasSubscribers = (try? db.hasEnabledWebhook(for: .meetingCompleted)) ?? false
        if hasSubscribers {
            let folder = host.folder(finished)
            let notifyWebhook = host.onWebhookEnqueued
            let completedMeeting = finished
            Task.detached(priority: .utility) { [log = Self.log] in
                let segments: [TranscriptSegment]
                do {
                    segments = try db.fetchSegments(meetingID: meetingID, finalOnly: true, includeWords: false)
                } catch {
                    log.error("Could not read the completed transcript for webhook delivery")
                    return
                }
                WebhookService.enqueue(
                    event: .meetingCompleted,
                    payload: MeetingCompletedPayload(
                        timestamp: .now,
                        meeting: MeetingDetailDTO(completedMeeting, folder: folder),
                        transcript: segments.map(SegmentDTO.init)),
                    database: db)
                await notifyWebhook()
            }
        }
        return finished
    }

    /// Manual and API requests. While the pipeline owns the meeting they are
    /// refused: its own pass runs once speakers are relabelled.
    @discardableResult
    func enhance(meetingID: String, options: NotesEnhanceOptions = .init()) async -> EnhanceOutcome {
        guard jobs[meetingID] == nil, enhanceTasks[meetingID] == nil else { return .alreadyRunning }
        return await runEnhance(meetingID: meetingID, options: options)
    }

    /// The notes buttons clean speaker bleed first, so meetings processed
    /// before the filter existed get it too; once cleaned it is a no-op.
    func regenerateNotes(
        meetingID: String, options: NotesEnhanceOptions = .init()
    ) async -> EnhanceOutcome {
        guard jobs[meetingID] == nil, enhanceTasks[meetingID] == nil else { return .alreadyRunning }
        return await runEnhance(meetingID: meetingID, cleaningBleed: true, options: options)
    }

    /// Reserves the meeting (enhanceTasks, enhancingMeetingIDs) before its
    /// first suspension, so a second request, Transcribe again or the
    /// pipeline sees it busy from the start.
    private func runEnhance(
        meetingID: String,
        cleaningBleed: Bool = false,
        options: NotesEnhanceOptions = .init()
    ) async -> EnhanceOutcome {
        enhancingMeetingIDs.insert(meetingID)
        activeEnhanceLabels[meetingID] = AskPreferences.activeProviderSummary(options: options)
        if workStartedAt[meetingID] == nil { workStartedAt[meetingID] = .now }
        let task = Task {
            if cleaningBleed,
                Self.canRewriteTranscript(status: try? database.fetchMeeting(id: meetingID)?.status)
            {
                // Explicit request: meetings without word timings get the coarse matcher.
                await cleanSpeakerBleed(meetingID: meetingID, allowCoarseTiming: true)
            }
            return await generateNotes(meetingID: meetingID, options: options)
        }
        enhanceTasks[meetingID] = task
        let outcome = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if enhanceTasks[meetingID] == task {
            enhanceTasks[meetingID] = nil
            enhancingMeetingIDs.remove(meetingID)
            activeEnhanceLabels.removeValue(forKey: meetingID)
            if processingMeetingID != meetingID {
                workStartedAt.removeValue(forKey: meetingID)
            }
        }
        return outcome
    }

    private func generateNotes(
        meetingID: String, options: NotesEnhanceOptions = .init()
    ) async -> EnhanceOutcome {
        guard !Task.isCancelled else { return .failed("Cancelled") }
        let db = database
        enhanceErrors[meetingID] = nil
        let params = AskPreferences.resolvedEnhanceParameters(options: options)
        let providerID = params.providerID

        do {
            guard var meeting = try db.fetchMeeting(id: meetingID) else { return .nothingToEnhance }
            if let chosenTemplateID = options.templateID, meeting.templateID != chosenTemplateID {
                meeting.templateID = chosenTemplateID
                try host.update(meeting)
            }
            let prompt = try await TaskSupport.runDetached { [meeting] () throws -> String? in
                try Task.checkCancellation()
                let segments = try db.fetchSegments(meetingID: meetingID, finalOnly: true, includeWords: false)
                guard !segments.isEmpty || meeting.notesMarkdown.contains(where: { !$0.isWhitespace })
                else { return nil }
                let template = try meeting.templateID.flatMap { try db.fetchTemplate(id: $0) }
                    ?? MeetingTemplate.builtins.first
                return EnhancementService.prompt(for: meeting, segments: segments, template: template)
            }
            try Task.checkCancellation()
            guard let prompt else { return .nothingToEnhance }
            let raw = try await LLMService.generate(
                providerID: providerID,
                prompt: prompt,
                fast: params.fast,
                model: params.model,
                effort: params.effort,
                speedTier: params.speedTier,
                timeout: params.timeout)
            try Task.checkCancellation()
            host.onAuthStatusChanged(nil)
            try applyEnhancement(raw: raw, meetingID: meetingID)
            return .ran
        } catch is CancellationError {
            return .failed("Cancelled")
        } catch {
            guard !Task.isCancelled else { return .failed("Cancelled") }
            let message = Self.enhancementFailureMessage(error, providerID: providerID)
            Self.llmLog.error(
                "enhancement failed (provider=\(providerID, privacy: .public), meeting=\(meetingID, privacy: .public)): \(Self.enhancementFailureKind(error), privacy: .public)"
            )
            enhanceErrors[meetingID] = "Notes not written. " + message
            if (error as? LLMError)?.reason == .signedOut {
                let hint = LLMProviders.spec(id: providerID)?.loginHint
                    ?? "Open Settings → AI to test or sign in."
                host.onAuthStatusChanged("AI provider isn't signed in. \(hint)")
            }
            return .failed(message)
        }
    }

    /// Only what says that signing in failed or is needed. Programs also print
    /// “Logged in as…” or “Loaded cached credentials” before failing for another reason.
    nonisolated static func looksLikeAuthFailure(_ message: String) -> Bool {
        message.replacingOccurrences(of: "’", with: "'")
            .range(of: authFailure, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private nonisolated static let authFailure = [
        #"\b(not|never|no longer|isn't|aren't) (currently |yet )?(logged|signed)[ -]?in"#,
        #"\b(logged|signed) out\b"#,
        #"\b(not|isn't|aren't) authenticated|\bunauthenticated|\bunauthori[sz]ed"#,
        #"\b(failed to|could not|couldn't|unable to|must|(?<!no )(?<!not )(?<!n't )need to|please|error) (re-?)?(authenticat(e|ing)|log ?in|sign ?in)\b"#,
        #"\b(log|sign) in to (continue|use)\b|\b(must|(?<!no )(?<!not )(?<!n't )need to) be (logged|signed) in\b"#,
        #"\b(run|use)\W+([\w-]+ ){0,2}/?login\b"#,
        #"\b(auth|authentication|authorization|log[ -]?in|sign[ -]?in|session)[ _](is |has )?(error|failed|failure|required|expired)\b"#,
        #"\bset an auth method"#,
        #"\b(invalid|incorrect|missing|expired|no|no valid) ([\w-]+ )?(x-)?(credentials?|api[ _-]?key)\b"#,
        #"\b(credentials?|api[ _-]?key) (is |are |has |have )?(been )?(not (valid|found|set)|invalid|missing|expired|revoked|required)\b"#,
        #"\bcould not (load|find) (the |any )?(default )?credentials"#,
        #"\btoken (is |has |was )?(been )?(expired|revoked|invalid)\b|\btoken could not be refreshed|\binvalid_grant\b"#,
        #"\b(error|status|code|http\S*)\W{0,3}401\b|\(401\)"#,
    ].joined(separator: "|")

    /// What happened and what to do, for the person: no codes, and nothing the
    /// program printed.
    static func enhancementFailureMessage(_ error: Error, providerID: String? = nil) -> String {
        let name = providerID.map(LLMProviders.shortName) ?? "The AI"
        let orAnother = "or choose another AI in Settings → AI."
        switch (error as? LLMError)?.reason {
        case .missing:
            return "\(name) isn’t installed on this Mac. Install it, \(orAnother)"
        case .unknownProvider:
            return "The chosen AI isn’t available. Choose another one in Settings → AI."
        case .signedOut:
            let hint = providerID.flatMap(LLMProviders.spec)?.loginHint ?? "Open it once in Terminal to sign in."
            return "\(name) isn’t signed in. \(hint) You can also choose another AI in Settings → AI."
        case .usageLimit:
            return "\(name) has reached its usage limit. Try again when it resets, \(orAnother)"
        case .offline:
            return "\(name) couldn’t connect. Check your internet connection and try again."
        case .tooSlow:
            return "\(name) took too long to answer. Try again, or choose a faster model in Settings → AI."
        case .noAnswer:
            return "\(name) didn’t answer. Try again. If it keeps happening, test it in Settings → AI."
        case .stopped:
            return "\(name) stopped before finishing. Try again. If it keeps happening, test it in Settings → AI."
        case nil:
            return "Something went wrong on this Mac. Try again. If it keeps happening, quit Grañipa and open it again."
        }
    }

    /// Only the kind of failure: the program’s own message may quote the meeting.
    static func enhancementFailureKind(_ error: Error) -> String {
        DiarizationService.errorKind(error) + ((error as? LLMError).map { " (\($0.reason))" } ?? "")
    }

    private func applyEnhancement(raw: String, meetingID: String) throws {
        let db = database
        guard var updated = try db.fetchMeeting(id: meetingID) else { throw CancellationError() }
        guard let result = try? EnhancementService.parse(raw) else {
            // The model replied but we couldn't structure it (e.g. unescaped verbatim
            // quotes or a truncated reply). Keep its work as the report instead of
            // discarding everything, and surface a non-blocking notice.
            updated.enhancedNotesMarkdown = EnhancementService.salvagedReport(from: raw)
            try host.update(updated)
            ToastController.shared.show(
                "Notes saved, but couldn't format fully", style: .warning)
            return
        }

        updated.summary = result.summary
        updated.enhancedNotesMarkdown = result.enhancedNotes
        try updated.mergeProposedTasks(result.actionItems ?? [])
        updated.emailDraft = result.emailDraft
        if ["Untitled meeting", "Untitled note"].contains(updated.title), let title = result.title, !title.isEmpty {
            updated.title = title
        }
        try host.update(updated)
        if processingMeetingID == meetingID {
            pendingEnhancedWebhooks.insert(meetingID)
        } else {
            enqueueEnhancedWebhook(meetingID)
        }
    }

    private func enqueueEnhancedWebhook(_ id: String) {
        let db = database
        if (try? db.hasEnabledWebhook(for: .notesEnhanced)) == true, let updated = try? db.fetchMeeting(id: id) {
            let folder = host.folder(updated)
            let notifyWebhook = host.onWebhookEnqueued
            Task.detached(priority: .utility) {
                WebhookService.enqueue(
                    event: .notesEnhanced,
                    payload: NotesEnhancedPayload(
                        timestamp: .now,
                        meeting: MeetingDetailDTO(updated, folder: folder)),
                    database: db)
                await notifyWebhook()
            }
        }
    }
}

/// When a meeting may go through the pipeline again from its saved audio.
enum MeetingReprocessing {
    enum LaunchAction: Equatable {
        case keep
        case reprocess
        case markReady
    }

    /// A meeting left processing goes back through the pipeline once. One
    /// whose previous re-run never finished (it may have crashed or hung the
    /// app) becomes ready instead, as does one without audio or one left
    /// recording; Transcribe again stays available for them.
    static func launchAction(
        status: MeetingStatus, hasAudio: Bool, attemptUnfinished: Bool
    ) -> LaunchAction {
        switch status {
        case .ready: .keep
        case .recording: .markReady
        case .processing: hasAudio && !attemptUnfinished ? .reprocess : .markReady
        }
    }

    static func canTranscribeAgain(
        status: MeetingStatus, isRecording: Bool, isEnhancing: Bool, hasAudio: Bool
    ) -> Bool {
        status == .ready && !isRecording && !isEnhancing && hasAudio
    }

    private static let attemptsKey = "recoveryAttemptMeetingIDs"

    static func unfinishedAttempts(_ defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: attemptsKey) ?? [])
    }

    static func forgetAttempts(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: attemptsKey)
    }

    static func recordAttempt(
        meetingID: String, unfinished: Bool, _ defaults: UserDefaults = .standard
    ) {
        var ids = unfinishedAttempts(defaults)
        if unfinished { ids.insert(meetingID) } else { ids.remove(meetingID) }
        defaults.set(Array(ids).sorted(), forKey: attemptsKey)
    }
}
