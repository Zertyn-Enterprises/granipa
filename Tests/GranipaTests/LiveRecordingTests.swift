import AppKit
import Foundation
import GRDB
import SwiftUI
import Testing

@testable import Granipa

@Suite struct LiveStageStateTests {
    @Test func startingMapsToStarting() {
        #expect(
            LiveStage.state(isRecording: false, isStarting: true, transcriptionPhase: nil)
                == .starting)
        #expect(
            LiveStage.state(isRecording: false, isStarting: true, transcriptionPhase: .live)
                == .starting)
    }

    @Test func recordingMapsNilPreparingAndLiveToRecording() {
        #expect(
            LiveStage.state(isRecording: true, isStarting: false, transcriptionPhase: nil)
                == .recording)
        #expect(
            LiveStage.state(isRecording: true, isStarting: false, transcriptionPhase: .live)
                == .recording)
        #expect(
            LiveStage.state(isRecording: true, isStarting: true, transcriptionPhase: .preparing)
                == .recording)
    }

    @Test func liveFailureStillCaptures() {
        let state = LiveStage.state(
            isRecording: true, isStarting: false, transcriptionPhase: .failed("model missing"))
        #expect(state == .transcriptionFailed("model missing"))
        #expect(state?.isCapturing == true)
    }

    @Test func onlyStartingCapturesNothing() {
        #expect(LiveStageState.starting.isCapturing == false)
        #expect(LiveStageState.recording.isCapturing == true)
    }

    @Test func idleHidesTheStage() {
        #expect(
            LiveStage.state(isRecording: false, isStarting: false, transcriptionPhase: .live)
                == nil)
    }
}

@Suite struct LiveStageFormatTests {
    @Test func elapsedFormatting() {
        #expect(LiveStageFormat.elapsed(0) == "0:00")
        #expect(LiveStageFormat.elapsed(9) == "0:09")
        #expect(LiveStageFormat.elapsed(65) == "1:05")
        #expect(LiveStageFormat.elapsed(599) == "9:59")
        #expect(LiveStageFormat.elapsed(3599) == "59:59")
        #expect(LiveStageFormat.elapsed(3600) == "1:00:00")
        #expect(LiveStageFormat.elapsed(3661) == "1:01:01")
        #expect(LiveStageFormat.elapsed(45294) == "12:34:54")
        #expect(LiveStageFormat.elapsed(-5) == "0:00")
    }
}

@Suite struct LevelHistoryTests {
    @Test func clampsAndKeepsMostRecent() {
        var history = LevelHistory(capacity: 4)
        for level in [0.1 as Float, 1.7, -0.2, 0.5, 0.9] {
            history.append(level)
        }
        #expect(history.samples == [1.0, 0.0, 0.5, 0.9])
    }

    @Test func startsEmpty() {
        #expect(LevelHistory().samples.isEmpty)
        #expect(LevelHistory().capacity == 64)
    }
}

@Suite struct LiveStageLayoutTests {
    @Test func twoColumnThreshold() {
        #expect(!LiveStageLayout.isTwoColumn(width: 712))
        #expect(!LiveStageLayout.isTwoColumn(width: 732))
        #expect(!LiveStageLayout.isTwoColumn(width: 863))
        #expect(LiveStageLayout.isTwoColumn(width: 864))
        #expect(LiveStageLayout.isTwoColumn(width: 872))
        #expect(LiveStageLayout.isTwoColumn(width: 880))
        #expect(LiveStageLayout.isTwoColumn(width: 964))
    }

    /// The shipping window's content column must earn the two-column layout —
    /// a threshold above it buried the notes card under the stage.
    @Test func defaultWindowColumnEarnsTwoColumns() {
        let column = ShellLayout.defaultWindowWidth - ShellLayout.sidebarWidth
        #expect(LiveStageLayout.isTwoColumn(width: column))
    }

    @Test func notesSitBesideTranscriptOnlyWhenWideAndTranscriptExists() {
        #expect(
            LiveStageLayout.arrangement(width: 872, hasTranscript: true)
                == .notesBesideTranscript)
        #expect(LiveStageLayout.arrangement(width: 872, hasTranscript: false) == .stacked)
        #expect(LiveStageLayout.arrangement(width: 864, hasTranscript: true) == .notesBesideTranscript)
        #expect(LiveStageLayout.arrangement(width: 863, hasTranscript: true) == .stacked)
        #expect(LiveStageLayout.arrangement(width: 712, hasTranscript: true) == .stacked)
    }
}

@Suite struct MeetingEditorMergeTests {
    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue())
    }

    /// Regression guard for the stale editor snapshot: a debounced save that
    /// fires after Stop must not roll status/endedAt/audio paths back to the
    /// pre-stop values the editor copied at init.
    @Test func editorEditsMergeOntoPipelineWrites() throws {
        let db = try makeDatabase()
        let folder = Folder.new(name: "Team", team: nil)
        try db.save(folder)
        try db.save(
            MeetingTemplate(id: "template-2", name: "Retro", prompt: "p", isBuiltin: false))
        var recording = Meeting.new(title: "Weekly sync", language: "es-ES")
        recording.status = .recording
        recording.startedAt = Date(timeIntervalSince1970: 100)
        try db.save(recording)

        // Stop landed while the editor was open.
        var stopped = recording
        stopped.status = .processing
        stopped.endedAt = Date(timeIntervalSince1970: 400)
        stopped.audioMicPath = "/tmp/mic.m4a"
        stopped.audioSystemPath = "/tmp/system.m4a"
        try db.save(stopped)

        // The debounced save fires with the stale editor copy.
        var edited = recording
        edited.title = "Renamed sync"
        edited.notesMarkdown = "decision: ship friday"
        edited.folderID = folder.id
        edited.templateID = "template-2"
        try db.save(Meeting.mergingEditorEdits(edited, baseline: recording, into: stopped))

        let fetched = try #require(try db.fetchMeeting(id: recording.id))
        #expect(fetched.title == "Renamed sync")
        #expect(fetched.notesMarkdown == "decision: ship friday")
        #expect(fetched.folderID == folder.id)
        #expect(fetched.templateID == "template-2")
        #expect(fetched.status == .processing)
        #expect(abs(fetched.endedAt!.timeIntervalSince(stopped.endedAt!)) < 0.001)
        #expect(fetched.audioMicPath == "/tmp/mic.m4a")
        #expect(fetched.audioSystemPath == "/tmp/system.m4a")
        #expect(abs(fetched.startedAt!.timeIntervalSince(recording.startedAt!)) < 0.001)
    }

    @Test func mergeKeepsEnhancementOutput() {
        var current = Meeting.new(title: "Standup", language: "en-US")
        current.summary = "pipeline summary"
        current.enhancedNotesMarkdown = "## enhanced"
        current.actionItemsJSON = "[]"
        current.emailDraft = "draft"
        var edited = current
        edited.title = "Standup — Q3"
        let merged = Meeting.mergingEditorEdits(edited, baseline: current, into: current)
        #expect(merged.title == "Standup — Q3")
        #expect(merged.summary == "pipeline summary")
        #expect(merged.enhancedNotesMarkdown == "## enhanced")
        #expect(merged.actionItemsJSON == "[]")
        #expect(merged.emailDraft == "draft")
    }

    /// Only fields changed since the editor's baseline overwrite the store.
    @Test(arguments: [
        // (store title, editor title, editor notes, store folder, editor folder) → title, notes, folder
        ("AI title", "Untitled meeting", "typed", "f1", "f1", "AI title", "typed", "f1"),
        ("Untitled meeting", "Mine", "", "f1", "f1", "Mine", "", "f1"),
        ("Untitled meeting", "Untitled meeting", "", "f2", "f1", "Untitled meeting", "", "f2"),
        ("Untitled meeting", "Untitled meeting", "", "f2", "f3", "Untitled meeting", "", "f3"),
        ("AI title", "Untitled meeting", "", "f2", "f1", "AI title", "", "f2"),
    ])
    func mergeWritesOnlyEditedFields(
        _ c: (String, String, String, String, String, String, String, String)
    ) {
        var baseline = Meeting.new(title: "Untitled meeting", language: "auto")
        baseline.folderID = "f1"
        var current = baseline
        current.title = c.0
        current.folderID = c.3
        var edited = baseline
        edited.title = c.1
        edited.notesMarkdown = c.2
        edited.folderID = c.4
        let merged = Meeting.mergingEditorEdits(edited, baseline: baseline, into: current)
        #expect(merged.title == c.5)
        #expect(merged.notesMarkdown == c.6)
        #expect(merged.folderID == c.7)
    }
}

@Suite struct RecordingQuietTests {
    @Test func onlyAWholeHistoryOfSilenceIsQuiet() {
        var levels = LevelHistory(capacity: 4)
        for _ in 0..<3 { levels.append(0) }
        #expect(!levels.isQuiet)
        levels.append(0.1)
        #expect(levels.isQuiet && !levels.isFlat)
        levels.append(0.6)
        #expect(!levels.isQuiet)
        for _ in 0..<4 { levels.append(0) }
        #expect(levels.isQuiet && levels.isFlat)
    }
}

@Suite struct ProcessingTitleTests {
    @Test @MainActor func eachWaitSaysWhatItWaitsFor() {
        #expect(
            AppState.processingTitle(stage: .transcribingCall, running: "a", meetingID: "a")
                == "Transcribing the call…")
        #expect(
            AppState.processingTitle(stage: nil, running: "a", meetingID: "a") == "Finishing the transcript…")
        #expect(
            AppState.processingTitle(stage: nil, running: "b", meetingID: "a")
                == "Waiting for another recording to finish…")
        #expect(
            AppState.processingTitle(stage: nil, running: nil, meetingID: "a") == "Processing this recording…")
    }
}

@Suite @MainActor struct LastLinesTests {
    private func height(_ text: String, size: CGFloat) -> CGFloat {
        NSHostingView(
            rootView: LastLines(text: Text(text).font(.system(size: size)), lines: 2)
                .frame(width: 200)
        ).fittingSize.height
    }

    /// More words never move what is below, nor leave half a line in sight.
    @Test(arguments: [13, 15, 15.5, 17] as [CGFloat])
    func alwaysAsTallAsItsLines(size: CGFloat) {
        let long = String(repeating: "one more word ", count: 40)
        let two = height("first line\nsecond line", size: size)
        #expect(height(long, size: size) == two)
        #expect(height("short", size: size) == two)
    }
}

#if DEBUG
/// The captions in the small window and over the screen, as the app draws them.
@Suite @MainActor struct LiveCaptionsStillnessTests {
    private let app: AppState
    private let live: TranscriptionCoordinator
    private let meeting: Meeting

    init() throws {
        app = AppState(database: try AppDatabase(writer: try DatabaseQueue()))
        var meeting = Meeting.new(title: "Invented", language: "en-US")
        meeting.status = .recording
        try app.database?.save(meeting)
        app.refreshMeetings()
        // Never started, so it opens nothing.
        let session = RecordingSession(
            meetingID: meeting.id, directory: FileManager.default.temporaryDirectory) { _, _ in }
        live = TranscriptionCoordinator(
            meetingID: meeting.id, language: "en-US", session: session, database: try #require(app.database))
        app.rehearse(transcription: live)
        app.recorder.rehearse(meeting.id, startedAt: .now)
        self.meeting = meeting
    }

    private func finished(_ text: String) -> TranscriptSegment {
        .new(
            meetingID: meeting.id, channel: .mic, speaker: "Me", text: text,
            startSeconds: 0, endSeconds: 1, isFinal: true)
    }

    private func picture(_ view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        return image
    }

    /// Rows, from the top, where the speaker's name is drawn: nothing else is blue.
    private func nameRows(_ image: NSBitmapImageRep) -> ClosedRange<Int>? {
        let rows = (0..<image.pixelsHigh).filter { y in
            (0..<image.pixelsWide / 6).contains { x in
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.alphaComponent > 0.5 && color.blueComponent - color.redComponent > 0.3
            }
        }
        guard let first = rows.first, let last = rows.last else { return nil }
        return first...last
    }

    private func expectStillness(keepsFinal: Bool, _ show: () throws -> NSView) throws {
        live.rehearse(.preparing)
        let size = try show().frame.size
        live.rehearse(.live)
        #expect(try show().frame.size == size)

        var names = Set<ClosedRange<Int>>()
        for lines in [1, 2, 3, 10] {
            let sentence = (1...lines).map { "Line \($0) of what is being said." }.joined(separator: "\n")
            for final in [true, false] {
                live.rehearse(.live, segments: final ? [finished(sentence)] : [], mic: final ? "" : sentence)
                let view = try show()
                #expect(view.frame.size == size)
                names.insert(try #require(nameRows(try picture(view))))
            }
            // The mic echo must never add a blue "Me". Only the overlay retains the final one.
            live.rehearse(.live, segments: [finished(sentence)], mic: "Echo", system: sentence)
            let both = try show()
            #expect(both.frame.size == size)
            let me = nameRows(try picture(both))
            #expect(me == (keepsFinal ? names.first : nil))
        }
        #expect(names.count == 1)
        live.rehearse(.live, warning: "Audio unavailable")
        #expect(try show().frame.height > size.height)
    }

    @Test func theBoxOverTheScreenStaysPut() throws {
        try expectStillness(keepsFinal: true) {
            let host = NSHostingView(rootView: CaptionsOverlayView().environment(app))
            host.frame.size = host.fittingSize
            return host
        }
    }

    @Test func theSmallWindowStaysPut() throws {
        try expectStillness(keepsFinal: false) {
            // Sized to its content as soon as it opens.
            try #require(RecordingHUDPanel(app: app, meetingID: meeting.id, startedAt: .now).contentView)
        }
    }

    /// Emoji and other scripts come from taller fonts, and the box holds them too.
    @Test(arguments: ["hello there 🎉👏 ", "会議の予定を確認します。", "مرحبا بكم في الاجتماع ", "สวัสดีครับทุกคน "])
    func otherScriptsFitTheSameBox(text: String) {
        func height(_ text: String) -> CGFloat {
            NSHostingView(
                rootView: LiveTranscriptSnippet(
                    lastSegment: nil, volatileSystem: text, volatileMic: "",
                    style: .captions).frame(width: 600)
            ).fittingSize.height
        }
        #expect(height(text) == height("short"))
        #expect(height(String(repeating: text, count: 40)) == height("short"))
    }
}

@Suite @MainActor struct RecordingStageFitTests {
    /// In the smallest window the page under the title is some 430 points
    /// high: the card with the clock and Stop has to leave room for the notes.
    @Test func theCardLeavesRoomForNotesInTheSmallestWindow() throws {
        let app = AppState(database: try AppDatabase(writer: try DatabaseQueue()))
        var meeting = Meeting.new(title: "Invented", language: "en-US")
        meeting.status = .recording
        try app.database?.save(meeting)
        app.refreshMeetings()
        let width = ShellLayout.minWidth - ShellLayout.sidebarWidth - 1 - 2 * Theme.spaceXL
        func height() -> CGFloat {
            NSHostingView(
                rootView: LiveRecordingView(meeting: meeting, quickNote: {}).environment(app).frame(width: width)
            ).fittingSize.height
        }
        app.recorder.rehearse(meeting.id)
        let starting = height()
        app.recorder.rehearse(meeting.id, startedAt: .now.addingTimeInterval(-3_900))
        #expect(height() == starting)
        #expect((80...150).contains(starting))
        app.recorder.rehearse(
            meeting.id, startedAt: .now, micWarning: MicIssue.silent.message,
            systemWarning: SystemAudioIssue.startFailedMessage)
        #expect(height() > starting)
        #expect(height() < 300)
    }
}
#endif
