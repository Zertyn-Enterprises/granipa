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

    // MARK: Resuming

    @Test func resumingKeepsTheVoicesOfTheFirstPart() throws {
        try say(["Speaker 1", "Ana"])
        try db.saveMeetingSpeakerEmbeddings(
            meetingID: meeting.id, embeddings: ["Speaker 1": [1, 0, 0], "Ana": [0, 1, 0]])
        // The second part: someone new, and Ana again. Its lines are saved after its voices.
        try say(["Them", "Them"], from: 10)
        try db.saveMeetingSpeakerEmbeddings(
            meetingID: meeting.id, embeddings: ["Speaker 2": [0, 0, 1], "Ana": [0, 0.8, 0.6]])

        #expect(try rename(0, to: "Luis").onlyThisLine == false)
        let luis = try #require(try db.fetchVoiceprints().first { $0.name == "Luis" })
        #expect(luis.vector == [1, 0, 0])

        #expect(try rename(1, to: "Ana María").onlyThisLine == false)
        let ana = try #require(try db.fetchVoiceprints().first { $0.name == "Ana María" })
        #expect(VoiceprintMath.cosineSimilarity(ana.vector, [0, 1, 0]) > 0.9)
        #expect(ana.vector[2] > 0.1)
    }

    /// Transcribed again, "Speaker 1" may be someone else.
    @Test func transcribingAgainForgetsTheVoicesOfBefore() throws {
        try say(["Speaker 1", "Speaker 2"])
        try db.saveMeetingSpeakerEmbeddings(
            meetingID: meeting.id, embeddings: ["Speaker 1": [1, 0], "Speaker 2": [0, 1]])
        try db.replaceSegments(
            meetingID: meeting.id, channel: .system,
            with: [.new(
                meetingID: meeting.id, channel: .system, speaker: "Them", text: "again",
                startSeconds: 0, endSeconds: 1, isFinal: true)])
        try db.saveMeetingSpeakerEmbeddings(meetingID: meeting.id, embeddings: ["Speaker 1": [0, 1]])
        try db.renameSpeaker(meetingID: meeting.id, from: "Them", to: "Speaker 1")
        #expect(try db.renameSpeakerAndEnrollVoiceprint(meetingID: meeting.id, from: "Speaker 1", to: "Ana"))
        #expect(try db.fetchVoiceprints().map(\.vector) == [[0, 1]])
        #expect(try !db.renameSpeakerAndEnrollVoiceprint(meetingID: meeting.id, from: "Speaker 2", to: "Luis"))
    }
}
