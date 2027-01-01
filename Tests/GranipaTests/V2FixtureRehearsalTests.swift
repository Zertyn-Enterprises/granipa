#if DEBUG
import Foundation
import GRDB
import Testing

@testable import Granipa

/// An invented launch can be recorded, dictated to and asked, and reaches
/// neither the microphone nor the keyboard nor a real AI.
@Suite struct V2FixtureRehearsalTests {
    @Test func scenesAreNamedAndAWrongOneIsRefused() {
        func launch(_ extra: [String]) -> V2FixtureLaunch {
            V2FixtureRuntime.parseArguments(["Granipa", V2FixtureRuntime.flag, "shell"] + extra)
        }
        #expect(launch([]) == .run(.shell))
        #expect(V2FixtureRuntime.scene([]) == .talking)
        for scene in V2FixtureScene.allCases {
            #expect(launch([V2FixtureRuntime.sceneFlag, scene.rawValue]) == .run(.shell))
            #expect(V2FixtureRuntime.scene([V2FixtureRuntime.sceneFlag, scene.rawValue]) == scene)
        }
        for wrong in [[V2FixtureRuntime.sceneFlag], [V2FixtureRuntime.sceneFlag, "loud"]] {
            guard case .refuse = launch(wrong) else {
                Issue.record("\(wrong) must be refused")
                continue
            }
        }
    }

    /// Each stand-in is found before any real program, and answers what the
    /// app asked through the app's own arguments and decoding.
    @Test func theInventedAIAnswersForEveryProvider() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-invented-ai-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try V2FixtureAI.install(home: home.path, mood: .answers(thinking: 0, pace: 0))

        for spec in LLMProviders.all {
            let program = URL(fileURLWithPath: try #require(LLMProviders.extraSearchDirectories(home: home.path).first))
                .appendingPathComponent(spec.executableName)
            #expect(FileManager.default.isExecutableFile(atPath: program.path))
            for streaming in [true, false] {
                let notes = try await answer(
                    "Use these keys: \"enhanced_notes\"", spec, program, streaming: streaming, home: home)
                let parsed = try EnhancementService.parse(notes)
                #expect(parsed.summary?.isEmpty == false && parsed.actionItems?.count == 2)
            }
            let meeting = try await answer("## Question\nWhy?", spec, program, streaming: true, home: home)
            #expect(meeting == V2FixtureAI.meetingAnswer)
            let library = try await answer("## Meetings\n[#1]", spec, program, streaming: true, home: home)
            #expect(library == V2FixtureAI.libraryAnswer)
        }
    }

    @Test func theInventedAICanFail() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-invented-ai-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try V2FixtureAI.install(home: home.path, mood: .fails("You have reached your usage limit."))
        let spec = try #require(LLMProviders.spec(id: "claude"))
        await #expect(throws: LLMError.self) {
            try await answer(
                "Why?", spec, home.appendingPathComponent(".local/bin/claude"), streaming: true, home: home)
        }
    }

    /// Starting another recording, and thinking better of it, leaves the one
    /// that was being transcribed to finish.
    @Test @MainActor func anotherRecordingLeavesTheWorkToFinish() async throws {
        let (app, rehearsal) = try invented()
        let first = try #require(app.createMeeting(recordingParticipants: []))
        let work = rehearsal.transcribe(try recorded(first, in: app), in: app)

        rehearsal.record(in: app, meetingID: nil)
        let second = try #require(app.recorder.meetingID)
        #expect(second != first)
        rehearsal.stop(in: app)
        #expect(!app.recorder.isBusy)
        #expect(!app.meetings.contains { $0.id == second })

        await work.value
        #expect(app.meetings.first { $0.id == first }?.status == .ready)
        #expect(app.processingMeetingID == nil)
    }

    /// Cancel pressed just as the start was done: its next step is already due.
    @Test @MainActor func aCancelledStartNeverComesBack() async throws {
        let (app, rehearsal) = try invented()
        let id = try #require(app.createMeeting(recordingParticipants: []))
        rehearsal.record(in: app, meetingID: id)
        try await Task.sleep(for: .milliseconds(5))
        try #require(app.recorder.isStarting)
        holdTheMainThread(0.1)
        rehearsal.stop(in: app)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!app.recorder.isBusy)
    }

    private nonisolated func holdTheMainThread(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    /// The saved audio of an invented recording never reaches a speech model.
    @Test @MainActor func transcribeAgainIsInventedToo() async throws {
        let (app, _) = try invented()
        let id = try #require(app.createMeeting(recordingParticipants: []))
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-invented-\(UUID().uuidString).m4a")
        try Data("not audio".utf8).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        var meeting = try recorded(id, in: app)
        meeting.status = .ready
        meeting.audioMicPath = audio.path
        app.update(meeting)

        await app.transcribeAgain(meetingID: id)
        #expect(app.meetings.first { $0.id == id }?.status == .processing)
        for _ in 0..<500 where app.meetings.first(where: { $0.id == id })?.status != .ready {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The real work would have failed on that file, and said so.
        #expect(app.meetings.first { $0.id == id }?.status == .ready)
        #expect(app.loadError == nil)
    }

    /// Nobody speaks in it, so there is nothing to send to an AI.
    @MainActor private func invented() throws -> (AppState, V2FixtureRehearsal) {
        let app = AppState(database: try AppDatabase(writer: try DatabaseQueue()))
        let rehearsal = V2FixtureRehearsal(scene: .quiet, pace: 0.01)
        app.rehearsal = rehearsal
        return (app, rehearsal)
    }

    @MainActor private func recorded(_ id: String, in app: AppState) throws -> Meeting {
        var meeting = try #require(app.meetings.first { $0.id == id })
        meeting.status = .processing
        meeting.startedAt = .now.addingTimeInterval(-20)
        meeting.endedAt = .now
        app.update(meeting)
        return meeting
    }

    private func answer(
        _ prompt: String, _ spec: LLMProviderSpec, _ program: URL, streaming: Bool, home: URL
    ) async throws -> String {
        let (template, format) = spec.resolvedArguments(streaming: streaming, fast: true)
        let promptFile = home.appendingPathComponent("prompt.txt")
        let output = home.appendingPathComponent("output.txt")
        try Data(prompt.utf8).write(to: promptFile)
        try? FileManager.default.removeItem(at: output)
        let arguments = template.map {
            switch $0 {
            case LLMProviderSpec.promptFilePlaceholder: promptFile.path
            case LLMProviderSpec.outputPlaceholder: output.path
            default: $0
            }
        }
        let result = try await LLMRunner.run(
            executable: program, arguments: arguments, stdin: spec.promptViaStdin ? prompt : nil, timeout: 20)
        if let written = try? String(contentsOf: output, encoding: .utf8) { return written }
        guard streaming else { return result.stdout }
        var decoder = LLMStreamDecoder(format: format)
        _ = decoder.push(result.stdout)
        _ = decoder.finish()
        return decoder.finalText(rawStdout: result.stdout)
    }
}
#endif
