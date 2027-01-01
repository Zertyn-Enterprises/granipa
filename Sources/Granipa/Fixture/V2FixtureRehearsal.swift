#if DEBUG
import AVFoundation
import Foundation

/// Plays a recording, a dictation and an AI answer with invented content, so
/// every moment of them can be looked at: pressing Record, Stop, Dictate or
/// Ask does what it does in the app, only nothing listens and no AI answers.
@MainActor
final class V2FixtureRehearsal {
    struct Line: Sendable {
        let channel: AudioChannel
        let text: String
    }

    let scene: V2FixtureScene
    /// How long each step takes, over what is normal. Tests need no waiting.
    private let pace: Double
    private var playing: Task<Void, Never>?
    /// What was recorded before, one at a time. A new recording leaves it be.
    private var work: Task<Void, Never>?
    /// The meeting Record made, which goes away if its start is cancelled.
    private var draft: String?

    init(scene: V2FixtureScene, pace: Double = 1) {
        self.scene = scene
        self.pace = pace
    }

    nonisolated static let conversation: [Line] = [
        Line(channel: .system, text: "Thanks for joining. I want to settle the release plan today, and then look at what is blocking staging."),
        Line(channel: .mic, text: "Sounds good. I can start with the milestone dates."),
        Line(channel: .system, text: "We are on track, but the review step needs two more days than we planned, because the last round of comments came in late."),
        Line(channel: .mic, text: "Okay. I will update the dates in the release plan today and tell the design team."),
        Line(channel: .system, text: "The staging deploy is still waiting on the config change."),
        Line(channel: .mic, text: "Then nothing else goes out until that lands."),
        Line(channel: .system, text: "Agreed. Same time next week."),
    ]

    private static let dictated =
        "Thanks for the draft. I will read it this afternoon and send you my comments tomorrow "
        + "morning, together with the new dates for the review step."

    private var isLive: Bool { scene == .live || scene == .trouble }

    func prepare(_ app: AppState) throws {
        // Defaults that last as long as the process; Settings can change them.
        UserDefaults.standard.register(defaults: ["liveMeetingASR": isLive])
        try V2FixtureAI.install(
            home: NSHomeDirectory(),
            mood: scene == .trouble
                ? .fails("You have reached your usage limit. It resets at 6 PM.")
                : .answers(thinking: 5, pace: 0.07))
        CaptionsOverlayController.shared.attach(appState: app)
        app.dictation.testHooks = dictationHooks(for: app.dictation)
        app.dictation.onCommitted = { [weak app] text, duration, source in
            app?.recordDictation(text: text, duration: duration, sourceApp: source)
        }
    }

    // MARK: Recording

    func record(in app: AppState, meetingID: String?) {
        guard !app.recorder.isBusy, let db = app.database,
            let id = meetingID ?? app.createMeeting(recordingParticipants: []),
            app.meetings.first(where: { $0.id == id })?.hasAudio == false
        else { return }
        playing?.cancel()
        draft = meetingID == nil ? id : nil
        app.recorder.rehearse(id)
        playing = Task {
            guard await pause(2) else { return }
            // Nobody has spoken for over an hour: the widest clock there is.
            let started = Date.now.addingTimeInterval(scene == .quiet ? -3_852 : 0)
            guard var meeting = app.meetings.first(where: { $0.id == id }) else { return }
            meeting.status = .recording
            meeting.startedAt = started
            app.update(meeting)
            app.recorder.rehearse(id, startedAt: started)
            app.selectedMeetingID = id
            app.dictation.meetingIsRecording = true
            var live: TranscriptionCoordinator?
            if MeetingASRPolicy.usesLiveASR(), let directory = try? AppPaths.audioDirectory(meetingID: id) {
                // Never started, so it opens nothing.
                let session = RecordingSession(meetingID: id, directory: directory) { _, _ in }
                live = TranscriptionCoordinator(
                    meetingID: id, language: meeting.language, session: session, database: db)
                live?.rehearse(.preparing)
                app.rehearse(transcription: live)
            }
            app.showRecordingHUD()
            CaptionsOverlayController.shared.resetDismissed()
            CaptionsOverlayController.shared.setVisible(live != nil)

            var second = 0.0
            while await pause(0.25) {
                second += 0.25
                let level = levels(at: second)
                app.recorder.rehearse(
                    id, startedAt: started, mic: level.mic, system: level.system,
                    micWarning: scene == .trouble && second > 6 ? MicIssue.silent.message : nil,
                    systemWarning: scene == .trouble && second > 12 ? SystemAudioIssue.startFailedMessage : nil)
                if let live { hear(live, meetingID: id, at: second) }
            }
        }
    }

    /// The line being said arrives word by word, and then for good.
    private func hear(_ live: TranscriptionCoordinator, meetingID: String, at second: Double) {
        guard second >= 4 else { return }
        if scene == .trouble {
            if second == 9 { live.rehearse(.failed("The speech model couldn’t be downloaded.")) }
            return
        }
        let lines = segments(meetingID: meetingID)
        let said = lines.filter { $0.endSeconds + 4 <= second }
        let current = lines.first { $0.startSeconds + 4 <= second && $0.endSeconds + 4 > second }
        var partial = ""
        if let current {
            let words = current.text.split(separator: " ")
            let share: Double = (second - 4 - current.startSeconds) / 4
            partial = words.prefix(Int(share * Double(words.count))).joined(separator: " ")
        }
        live.rehearse(
            .live, segments: said, mic: current?.channel == .mic ? partial : "",
            system: current?.channel == .system ? partial : "")
    }

    func stop(in app: AppState) {
        playing?.cancel()
        guard let id = app.recorder.meetingID else { return }
        let started = app.recorder.startedAt
        app.recorder.rehearse(nil)
        app.dictation.meetingIsRecording = false
        app.hideRecordingHUD()
        CaptionsOverlayController.shared.setVisible(false)
        guard let started, var meeting = app.meetings.first(where: { $0.id == id }) else {
            if let draft { app.deleteMeeting(id: draft) }
            return
        }
        meeting.status = .processing
        meeting.endedAt = .now
        if let directory = try? AppPaths.audioDirectory(meetingID: id) {
            let length = min(Date.now.timeIntervalSince(started), 60)
            meeting.audioMicPath = try? Self.silence(in: directory, name: "mic.m4a", seconds: length)
            meeting.audioSystemPath = try? Self.silence(in: directory, name: "system.m4a", seconds: length)
        }
        app.update(meeting)
        transcribe(meeting, live: app.transcription?.meetingID == id ? app.transcription : nil, in: app)
    }

    /// Stop, and Transcribe again: the steps of the real work, one meeting
    /// after another, without opening the audio or any speech model.
    @discardableResult
    func transcribe(
        _ meeting: Meeting, live: TranscriptionCoordinator? = nil, in app: AppState
    ) -> Task<Void, Never> {
        let before = work
        let next = Task {
            await before?.value
            await process(meeting, live: live, in: app)
        }
        work = next
        return next
    }

    private func process(_ recorded: Meeting, live: TranscriptionCoordinator?, in app: AppState) async {
        let id = recorded.id
        guard let processor = app.processor, app.meetings.contains(where: { $0.id == id }) else { return }
        if let live {
            live.rehearse(.finishing, segments: live.liveSegments)
            processor.rehearse(nil, meetingID: id)
            _ = await pause(4)
            // A recording started meanwhile has its own.
            if app.transcription === live { app.rehearse(transcription: nil) }
        } else {
            for stage in [MeetingProcessor.Stage.transcribingAudio, .transcribingCall] {
                for step in 0...20 {
                    processor.rehearse(stage, progress: Double(step) / 20, meetingID: id)
                    _ = await pause(0.3)
                }
            }
        }
        // Transcribed again, the same voices say the same.
        if (try? app.database?.fetchSegments(meetingID: id))?.isEmpty == true {
            let seconds = (recorded.endedAt ?? .now).timeIntervalSince(recorded.startedAt ?? .distantPast)
            for segment in segments(meetingID: id) where segment.startSeconds < seconds {
                try? app.database?.save(segment)
            }
        }
        processor.rehearse(.identifyingSpeakers, meetingID: id)
        _ = await pause(3)
        processor.rehearse(.writingNotes, meetingID: id)
        await app.enhance(meetingID: id)
        processor.rehearse(nil, meetingID: nil)
        guard var meeting = app.meetings.first(where: { $0.id == id }) else { return }
        meeting.status = .ready
        app.update(meeting)
    }

    /// RMS of the microphone and of the call, as the real meters get them:
    /// whoever holds the turn is loud, with the short gaps of speech.
    private func levels(at second: Double) -> (mic: Float, system: Float) {
        guard scene != .quiet, second > 1 else { return (0, 0) }
        let theirs = Int(second / 5).isMultiple(of: 2)
        let wave = abs(sin(second * 2.3) * 0.6 + sin(second * 5.1 + 1) * 0.4)
        let loud = Float(wave < 0.12 ? 0 : 0.012 + 0.05 * wave)
        if scene == .trouble { return (0, second > 12 || !theirs ? 0 : loud) }
        return theirs ? (0.0007, loud) : (loud, 0)
    }

    func segments(meetingID: String) -> [TranscriptSegment] {
        guard scene != .quiet else { return [] }
        return Self.conversation.enumerated().map { index, line in
            let start = Double(index) * 5
            return TranscriptSegment(
                id: "fixture-said-\(meetingID)-\(index)", meetingID: meetingID, channel: line.channel,
                speaker: line.channel == .mic ? "Me" : "Them", text: line.text,
                startSeconds: start, endSeconds: start + 4.5, isFinal: true)
        }
    }

    /// A real file to open and play, with nothing in it.
    private static func silence(in directory: URL, name: String, seconds: TimeInterval) throws -> String {
        let url = directory.appendingPathComponent(name)
        let file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        let frames = AVAudioFrameCount(max(1, seconds) * 48_000)
        if let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) {
            buffer.frameLength = frames
            try file.write(from: buffer)
        }
        return url.path
    }

    /// False when what it belongs to was stopped meanwhile.
    private func pause(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds * pace))
        // It may have been stopped just as the time was up.
        return !Task.isCancelled
    }

    // MARK: Dictation

    /// Every step of a dictation. It never opens the microphone or pastes.
    private func dictationHooks(for dictation: DictationController) -> DictationTestHooks {
        let scene = scene
        var hooks = DictationTestHooks()
        hooks.presentsOverlay = true
        hooks.beforeCapture = { try? await Task.sleep(for: .milliseconds(1500)) }
        hooks.transcribe = { chunks in
            let speech = Task { @MainActor in
                guard scene != .quiet, await self.pause(2) else { return }
                var heard = ""
                for word in Self.dictated.split(separator: " ") {
                    heard += heard.isEmpty ? String(word) : " \(word)"
                    dictation.rehearse(preview: heard)
                    guard await self.pause(0.25) else { return }
                }
            }
            let voice = Task { @MainActor in
                var second = 0.0
                while scene != .quiet, await self.pause(0.08) {
                    second += 0.08
                    let wave = abs(sin(second * 7) * 0.6 + sin(second * 17 + 1) * 0.4)
                    dictation.rehearse(level: Float(wave < 0.15 ? 0.001 : 0.01 + 0.05 * wave))
                }
            }
            defer {
                speech.cancel()
                voice.cancel()
            }
            if scene == .trouble {
                try await Task.sleep(for: .seconds(4))
                throw DictationError.audioFormat
            }
            for await _ in chunks {}
            try await Task.sleep(for: .seconds(2))
            return dictation.preview
        }
        return hooks
    }
}
#endif
