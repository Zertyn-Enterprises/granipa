import Foundation
import Observation

@MainActor
@Observable
final class RecordingEngine {
    private(set) var isRecording = false
    private(set) var isStarting = false
    private(set) var meetingID: String?
    private(set) var startedAt: Date?
    private(set) var micLevel: Float = 0
    private(set) var systemLevel: Float = 0
    private(set) var systemAudioWarning: String?
    private(set) var micWarning: String?

    private(set) var session: RecordingSession?
    @ObservationIgnored private let levelGate = LevelGate()
    @ObservationIgnored private(set) var isStopping = false
    @ObservationIgnored private var startingSession: RecordingSession?
    @ObservationIgnored private var channelWatchTask: Task<Void, Never>?

    var isBusy: Bool { isRecording || isStarting }

    /// Both capture warnings in one string, for surfaces with room for one.
    var captureWarningText: String? {
        let text = [micWarning, systemAudioWarning].compactMap { $0 }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    func start(
        meetingID: String,
        fanOutChunks: Bool = MeetingASRPolicy.usesLiveASR()
    ) async throws -> RecordingSession {
        guard !isRecording, !isStarting else {
            throw NSError(
                domain: "Granipa", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Already recording another meeting."])
        }
        isStarting = true
        defer { isStarting = false }
        let directory = try AppPaths.audioDirectory(meetingID: meetingID)
        let gate = levelGate
        let session = RecordingSession(
            meetingID: meetingID,
            directory: directory,
            fanOutChunks: fanOutChunks
        ) {
            [weak self] channel, level in
            guard gate.shouldPublish(channel) else { return }
            let clamped = level < 0.0005 ? 0 : level
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                switch channel {
                case .mic:
                    if abs(self.micLevel - clamped) > 0.001 || (clamped == 0 && self.micLevel != 0) {
                        self.micLevel = clamped
                    }
                case .system:
                    if abs(self.systemLevel - clamped) > 0.001
                        || (clamped == 0 && self.systemLevel != 0)
                    {
                        self.systemLevel = clamped
                    }
                }
            }
        }
        startingSession = session
        self.meetingID = meetingID
        var micStarted = false
        defer {
            if !isRecording, startingSession === session {
                startingSession = nil
                self.meetingID = nil
            }
        }
        do {
            await Task.yield()
            try Task.checkCancellation()
            try await session.startMicOnControlQueue()
            micStarted = true
            try Task.checkCancellation()
            // Process-tap + aggregate device creation blocks for seconds on some
            // machines; never do it on the main actor (Record → Not Responding).
            await session.startSystemTapOnControlQueue()
            try Task.checkCancellation()
            guard startingSession === session else { throw CancellationError() }
        } catch {
            if micStarted, startingSession === session {
                startingSession = nil
                self.meetingID = nil
                await session.stop()
            }
            throw error
        }
        session.installListeners()
        let initialSystemWarning = session.systemTapFailed
            ? SystemAudioIssue.startFailedMessage : nil
        if systemAudioWarning != initialSystemWarning {
            systemAudioWarning = initialSystemWarning
        }
        self.session = session
        startingSession = nil
        self.startedAt = .now
        self.isRecording = true
        watchForDeadChannels(session: session)
        return session
    }

    private func watchForDeadChannels(session: RecordingSession) {
        channelWatchTask?.cancel()
        let startedInstant = ContinuousClock.now
        channelWatchTask = Task { [weak self, weak session] in
            var mic = MicHealthWatch()
            var system = SystemHealthWatch()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
                guard let self, let session, self.session === session, self.isRecording else {
                    return
                }
                let elapsed = Self.elapsedSeconds(since: startedInstant)
                checkMic(session, &mic)
                checkSystem(session, &system, elapsed: elapsed)
            }
        }
    }

    private static func elapsedSeconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let components = (ContinuousClock.now - start).components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func checkMic(_ session: RecordingSession, _ watch: inout MicHealthWatch) {
        let verdict = watch.tick(
            ChannelSample(
                buffers: session.micBufferCount, nonSilent: session.micNonSilentCount,
                framesWritten: session.micFramesWritten, startFailed: session.micStartFailed))
        if let recreateFile = verdict.restartRecreatingFile {
            session.restartMic(recreateFile: recreateFile)
        }
        switch verdict.warning {
        case .keep: break
        case .clear:
            if micWarning != nil { micWarning = nil }
        case .show(let issue):
            let message = issue.message
            if micWarning != message { micWarning = message }
        }
    }

    private func checkSystem(
        _ session: RecordingSession, _ watch: inout SystemHealthWatch, elapsed: TimeInterval
    ) {
        let verdict = watch.tick(
            ChannelSample(
                buffers: session.systemBufferCount, nonSilent: session.systemNonSilentCount,
                framesWritten: session.systemFramesWritten, startFailed: session.systemTapFailed),
            elapsed: elapsed)
        if verdict.restartTap {
            session.restartSystemTap()
        }
        let next = verdict.issue?.message
        if systemAudioWarning != next {
            systemAudioWarning = next
        }
    }

    #if DEBUG
    /// An invented recording opens no microphone: its state is set by hand.
    /// Without `startedAt` it is still starting; without a meeting, it is over.
    func rehearse(
        _ id: String?, startedAt: Date? = nil, mic: Float = 0, system: Float = 0,
        micWarning: String? = nil, systemWarning: String? = nil
    ) {
        meetingID = id
        self.startedAt = startedAt
        isStarting = id != nil && startedAt == nil
        isRecording = startedAt != nil
        micLevel = mic
        systemLevel = system
        self.micWarning = micWarning
        systemAudioWarning = systemWarning
    }
    #endif

    func stop() async -> (micURL: URL, systemURL: URL)? {
        guard let activeSession = session ?? startingSession, !isStopping else { return nil }
        isStopping = true
        startingSession = nil
        defer { isStopping = false }
        channelWatchTask?.cancel()
        channelWatchTask = nil
        await activeSession.stop()
        let urls = (activeSession.micURL, activeSession.systemURL)
        self.session = nil
        meetingID = nil
        startedAt = nil
        isRecording = false
        isStarting = false
        if micLevel != 0 { micLevel = 0 }
        if systemLevel != 0 { systemLevel = 0 }
        if systemAudioWarning != nil { systemAudioWarning = nil }
        if micWarning != nil { micWarning = nil }
        return urls
    }
}
