import Foundation
import GRDB
import Testing

@testable import Granipa

/// Whom a new name reaches, with invented meetings.
@Suite struct SpeakerRenameTests {
    private let db: AppDatabase
    private let meeting = Meeting.new(title: "Invented", language: "en-US")

    init() throws {
        db = try AppDatabase(writer: DatabaseQueue())
        try db.save(meeting)
    }

    private func say(_ speakers: [String], channel: AudioChannel = .system, from start: Double = 0) throws {
        try db.saveSegments(speakers.enumerated().map { index, speaker in
            .new(
                meetingID: meeting.id, channel: channel, speaker: speaker, text: "line \(index)",
                startSeconds: start + Double(index), endSeconds: start + Double(index) + 1, isFinal: true)
        })
    }

    private var speakers: [String] {
        get throws { try db.fetchSegments(meetingID: meeting.id).map(\.speaker) }
    }

    /// What the alert does for the line at `index`.
    @discardableResult
    private func rename(_ index: Int, to name: String) throws -> SpeakerRename {
        let lines = try db.fetchSegments(meetingID: meeting.id)
        let rename = SpeakerRename(lines[index], in: lines)
        _ = try rename.apply(name, in: db)
        return rename
    }

    @Test(arguments: ["Speaker 1", "Ana"])
    func anUnnamedLineIsNamedAloneOnceAnyVoiceIsToldApart(voice: String) throws {
        try say(["Them", voice, "Them", "Them"])
        let first = try rename(2, to: "Luis")
        #expect(try speakers == ["Them", voice, "Luis", "Them"])
        #expect(first.scope.contains("only to this line"))
        // And the next one too, also with a name already in the meeting.
        try rename(0, to: voice)
        #expect(try speakers == [voice, voice, "Luis", "Them"])
    }

    @Test func withNoVoiceToldApartEveryUnnamedLineIsNamed() throws {
        try say(["Them", "Them", "Them"])
        try say(["Me", "Me"], channel: .mic, from: 10)
        let all = try rename(1, to: "Ana")
        #expect(try speakers == ["Ana", "Ana", "Ana", "Me", "Me"])
        #expect(all.scope.contains("every line"))
    }

    /// The user's own name says nothing about who is on the call.
    @Test func aNamedMicrophoneIsNotAVoiceOfTheCall() throws {
        try say(["Them", "Them"])
        try say(["Me", "Me"], channel: .mic, from: 10)
        try rename(2, to: "Eva")
        #expect(try speakers == ["Them", "Them", "Eva", "Eva"])
        try rename(0, to: "Ana")
        #expect(try speakers == ["Ana", "Ana", "Eva", "Eva"])
    }

    @Test func aSeparatedVoiceIsNamedInAllItsLines() throws {
        try say(["Speaker 1", "Them", "Speaker 2", "Speaker 1"])
        try db.saveMeetingSpeakerEmbeddings(
            meetingID: meeting.id, embeddings: ["Speaker 1": [1, 0], "Speaker 2": [0, 1]])
        let voice = try rename(0, to: "Ana")
        #expect(try speakers == ["Ana", "Them", "Speaker 2", "Ana"])
        #expect(voice.scope.contains("every line"))
        #expect(try db.fetchVoiceprints().map(\.name) == ["Ana"])
    }

    /// A line nobody was recognised in teaches nobody's voice.
    @Test func namingOneLineRemembersNoVoice() throws {
        try say(["Them", "Speaker 1"])
        try db.saveMeetingSpeakerEmbeddings(meetingID: meeting.id, embeddings: ["Speaker 1": [1, 0]])
        try rename(0, to: "Ana")
        #expect(try db.fetchVoiceprints().isEmpty)
        try rename(1, to: "Luis")
        #expect(try db.fetchVoiceprints().map(\.name) == ["Luis"])
    }

    @Test func aLineOfAnotherMeetingKeepsItsSpeaker() throws {
        let other = Meeting.new(title: "Other", language: "en-US")
        try db.save(other)
        try db.save(.new(
            meetingID: other.id, channel: .system, speaker: "Them", text: "elsewhere",
            startSeconds: 0, endSeconds: 1, isFinal: true))
        try say(["Them", "Speaker 1"])
        try rename(0, to: "Ana")
        #expect(try db.fetchSegments(meetingID: other.id).map(\.speaker) == ["Them"])
    }

    @Test func anOpenRenameCannotChangeSpeakersOnceTranscriptionStarts() throws {
        try say(["Them", "Speaker 1", "Speaker 1", "Them"])
        try db.saveMeetingSpeakerEmbeddings(meetingID: meeting.id, embeddings: ["Speaker 1": [1, 0]])
        let lines = try db.fetchSegments(meetingID: meeting.id)
        let single = SpeakerRename(lines[0], in: lines)
        let voice = SpeakerRename(lines[1], in: lines)

        var processing = meeting
        processing.status = .processing
        try db.save(processing)
        _ = try single.apply("Ana", in: db)
        _ = try voice.apply("Luis", in: db)
        #expect(try speakers == ["Them", "Speaker 1", "Speaker 1", "Them"])
        #expect(try db.fetchVoiceprints().isEmpty)
    }

    @Test(arguments: [
        MeetingProcessor.Stage.transcribingAudio, .transcribingCall, .identifyingSpeakers, .writingNotes, .organizing,
    ])
    func onlyTheStagesThatRewriteTextBlockRenaming(stage: MeetingProcessor.Stage) throws {
        var processing = meeting
        processing.status = .processing
        try db.save(processing)
        try say(["Them", "Speaker 1", "Them"])
        let lines = try db.fetchSegments(meetingID: meeting.id)
        let rename = SpeakerRename(lines[0], in: lines)
        let ready = stage == .writingNotes || stage == .organizing
        #expect(SpeakerRename.canRename(status: processing.status, stage: stage) == ready)
        let applied = try rename.apply("Ana", in: db, stage: stage)
        #expect((applied != nil) == ready)
        #expect(try speakers == [ready ? "Ana" : "Them", "Speaker 1", "Them"])
    }

    @Test func aQueuedMeetingWaitsForItsOwnTranscript() {
        #expect(!SpeakerRename.canRename(status: .recording, stage: nil))
        #expect(!SpeakerRename.canRename(status: .processing, stage: nil))
        #expect(SpeakerRename.canRename(status: .ready, stage: nil))
    }

    // MARK: Where a line is named

    /// Which lines show who speaks, and so can be named from there.
    @MainActor private func named(_ speaker: String? = nil) throws -> [Bool] {
        let lines = try db.fetchSegments(meetingID: meeting.id)
        return TranscriptRowsCache().rows(for: lines, query: "", speaker: speaker)
            .grouped.map { !$0.isContinuation }
    }

    @MainActor @Test func everyLineNamedAloneShowsItsLabel() throws {
        try say(["Them", "Them", "Speaker 1", "Speaker 1", "Them", "Them"])
        #expect(try named() == [true, true, true, false, true, true])
        // Also when only those without a name are listed.
        #expect(try named("Them") == [true, true, true, true])
    }

    @MainActor @Test func linesNamedTogetherShareTheirLabel() throws {
        try say(["Them", "Them", "Them"])
        #expect(try named() == [true, false, false])
    }

    @MainActor @Test func retranscriptionWarnsThatNamesWillBeRebuilt() {
        #expect(MeetingDetailView.retranscriptionWarning.contains("speaker names"))
        #expect(MeetingDetailView.retranscriptionWarning.contains("made again"))
    }

    // MARK: Recording into a meeting

    @Test func aMeetingWithTextIsNotRecordedOver() throws {
        #expect(try db.canRecord(into: meeting))
        try say(["Them"])
        #expect(try !db.canRecord(into: meeting))

        var recorded = Meeting.new(title: "Recorded", language: "en-US")
        recorded.audioMicPath = "/tmp/invented.m4a"
        try db.save(recorded)
        #expect(try !db.canRecord(into: recorded))
    }
}
