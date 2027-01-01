import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct AppDatabaseTests {
    private func makeDatabase() throws -> AppDatabase {
        try AppDatabase(writer: DatabaseQueue())
    }

    @Test func meetingRoundTrip() throws {
        let db = try makeDatabase()
        var meeting = Meeting.new(title: "Weekly sync", language: "en-US")
        meeting.notesMarkdown = "- talked about roadmap"
        try db.save(meeting)

        let fetched = try #require(try db.fetchMeeting(id: meeting.id))
        #expect(fetched.id == meeting.id)
        #expect(fetched.title == meeting.title)
        #expect(fetched.notesMarkdown == meeting.notesMarkdown)
        #expect(abs(fetched.createdAt.timeIntervalSince(meeting.createdAt)) < 0.001)
        #expect(try db.fetchMeetings().count == 1)
    }

    @Test func segmentsOrderedAndFiltered() throws {
        let db = try makeDatabase()
        let meeting = Meeting.new(title: "Test", language: "es-ES")
        try db.save(meeting)

        let second = TranscriptSegment.new(
            meetingID: meeting.id, channel: .system, speaker: "Them",
            text: "hola", startSeconds: 5.0, endSeconds: 7.0, isFinal: true)
        let first = TranscriptSegment.new(
            meetingID: meeting.id, channel: .mic, speaker: "Me",
            text: "hello", startSeconds: 1.0, endSeconds: 3.0, isFinal: false)
        try db.save(second)
        try db.save(first)

        let all = try db.fetchSegments(meetingID: meeting.id)
        #expect(all.map(\.text) == ["hello", "hola"])

        let finals = try db.fetchSegments(meetingID: meeting.id, finalOnly: true)
        #expect(finals.map(\.text) == ["hola"])
    }

    @Test func searchFindsTitleNotesAndTranscript() throws {
        let db = try makeDatabase()
        var byTitle = Meeting.new(title: "Quarterly Roadmap", language: "en-US")
        try db.save(byTitle)
        let byTranscript = Meeting.new(title: "Untitled meeting", language: "es-ES")
        try db.save(byTranscript)
        try db.save(
            TranscriptSegment.new(
                meetingID: byTranscript.id, channel: .system, speaker: "Them",
                text: "hablemos del presupuesto", startSeconds: 0, endSeconds: 2, isFinal: true))
        byTitle.notesMarkdown = "remember the budget"
        try db.save(byTitle)

        #expect(try db.searchMeetings(query: "roadmap").map(\.id) == [byTitle.id])
        #expect(try db.searchMeetings(query: "presupuesto").map(\.id) == [byTranscript.id])
        #expect(try db.searchMeetings(query: "budget").map(\.id) == [byTitle.id])
        #expect(try db.searchMeetings(query: "100%").isEmpty)
    }

    @Test func librarySearchJumpsToEarliestSpokenMatchEvenWhenNotesAlsoMatch() async throws {
        let db = try makeDatabase()
        var meeting = Meeting.new(title: "Budget 100%", language: "en-US")
        meeting.notesMarkdown = "Budget 100%"
        try db.save(meeting)
        let late = TranscriptSegment.new(
            meetingID: meeting.id, channel: .system, speaker: "Them", text: "Budget 100% later",
            startSeconds: 100, endSeconds: 101, isFinal: true)
        let early = TranscriptSegment.new(
            meetingID: meeting.id, channel: .mic, speaker: "Me", text: "Budget 100% first",
            startSeconds: 9, endSeconds: 10, isFinal: true)
        try db.saveSegments([late, early])

        for query in ["budg", "100%"] {
            let hits = try await db.searchMeetingHits(query: query)
            #expect(hits.map(\.matchedSegmentID) == [early.id])
            #expect(hits.first?.matchedSpeaker == "Me")
            #expect(hits.first?.matchedSnippet == early.text)
        }
    }

    @Test func libraryAskRanksMatchesInsideTheRequestedScopeAndKeepsCitationOrder() throws {
        let db = try makeDatabase()
        let outside = Meeting.new(title: "Budget outside", language: "en-US")
        let inside = Meeting.new(title: "Planning", language: "en-US")
        let recent = Meeting.new(title: "Updates", language: "en-US")
        for meeting in [outside, inside, recent] { try db.save(meeting) }
        let line = TranscriptSegment.new(
            meetingID: inside.id, channel: .mic, speaker: "Me", text: "Budget approved",
            startSeconds: 63, endSeconds: 64, isFinal: true,
            words: [TranscriptWord(text: "Budget", start: 63, end: 63.5)])
        try db.save(line)
        let (ranked, excerpts) = MeetingAskService.gatherLibraryContext(
            question: "Budget?", scopedMeetings: [recent, inside], limit: 1, full: false, database: db)
        #expect(ranked.map(\.id) == [inside.id])
        #expect(excerpts[inside.id] == "[1:03] Me: Budget approved")
    }

    @Test func deleteCascadesToSegments() throws {
        let db = try makeDatabase()
        let meeting = Meeting.new(title: "Test", language: "en-US")
        try db.save(meeting)
        try db.save(
            TranscriptSegment.new(
                meetingID: meeting.id, channel: .mic, speaker: "Me",
                text: "bye", startSeconds: 0, endSeconds: 1, isFinal: true))

        try db.deleteMeeting(id: meeting.id)
        #expect(try db.fetchSegments(meetingID: meeting.id).isEmpty)
    }

    @Test func replaceSegmentsOnlyTouchesChannel() throws {
        let db = try makeDatabase()
        let meeting = Meeting.new(title: "Test", language: "en-US")
        try db.save(meeting)
        try db.save(
            TranscriptSegment.new(
                meetingID: meeting.id, channel: .mic, speaker: "Me",
                text: "mine", startSeconds: 0, endSeconds: 1, isFinal: true))
        try db.save(
            TranscriptSegment.new(
                meetingID: meeting.id, channel: .system, speaker: "Them",
                text: "old", startSeconds: 1, endSeconds: 2, isFinal: true))

        let replacement = TranscriptSegment.new(
            meetingID: meeting.id, channel: .system, speaker: "Speaker 1",
            text: "new", startSeconds: 1, endSeconds: 2, isFinal: true)
        try db.replaceSegments(meetingID: meeting.id, channel: .system, with: [replacement])

        let all = try db.fetchSegments(meetingID: meeting.id)
        #expect(all.map(\.text) == ["mine", "new"])
        #expect(all.map(\.speaker) == ["Me", "Speaker 1"])
    }

    @Test func replacingAChannelKeepsTheEarlierRecording() throws {
        let db = try makeDatabase()
        let meeting = Meeting.new(title: "Test", language: "en-US")
        try db.save(meeting)
        func line(_ text: String, at start: Double) -> TranscriptSegment {
            .new(
                meetingID: meeting.id, channel: .system, speaker: "Them",
                text: text, startSeconds: start, endSeconds: start + 1, isFinal: true)
        }
        let earlier = line("earlier", at: 0)
        try db.save(earlier)
        try db.save(line("first try", at: 10))

        try db.replaceSegments(
            meetingID: meeting.id, channel: .system, with: [line("second try", at: 10)],
            keeping: [earlier.id])

        #expect(try db.fetchSegments(meetingID: meeting.id).map(\.text) == ["earlier", "second try"])
    }

    @Test func replacingFetchedSegmentsKeepsOnesSavedSince() throws {
        let db = try makeDatabase()
        let meeting = Meeting.new(title: "Test", language: "en-US")
        try db.save(meeting)
        let fetched = TranscriptSegment.new(
            meetingID: meeting.id, channel: .mic, speaker: "Me",
            text: "old", startSeconds: 0, endSeconds: 1, isFinal: true)
        try db.save(fetched)
        let savedSince = TranscriptSegment.new(
            meetingID: meeting.id, channel: .mic, speaker: "Me",
            text: "arrived later", startSeconds: 5, endSeconds: 6, isFinal: true)
        try db.save(savedSince)

        var cleaned = fetched
        cleaned.text = "cleaned"
        try db.replaceSegments([fetched], with: [cleaned])

        let all = try db.fetchSegments(meetingID: meeting.id)
        #expect(all.map(\.text) == ["cleaned", "arrived later"])
    }

    @Test func aStaleRewriteNeitherDuplicatesNorRevertsSegments() throws {
        let db = try makeDatabase()
        let meeting = Meeting.new(title: "Test", language: "en-US")
        try db.save(meeting)
        func mic(_ text: String) -> TranscriptSegment {
            TranscriptSegment.new(
                meetingID: meeting.id, channel: .mic, speaker: "Me",
                text: text, startSeconds: 0, endSeconds: 1, isFinal: true)
        }
        let original = mic("hola qué tal")
        try db.save(original)
        let snapshot = try db.fetchSegments(meetingID: meeting.id)

        // Two passes read the same rows; each writes pieces under new IDs.
        let first = mic("hola")
        #expect(try db.replaceSegments(snapshot, with: [first]))
        #expect(try !db.replaceSegments(snapshot, with: [mic("hola")]))
        #expect(try db.fetchSegments(meetingID: meeting.id) == [first])

        // A rename after the fetch must not be written back over.
        let renamedSnapshot = try db.fetchSegments(meetingID: meeting.id)
        try db.renameSpeaker(meetingID: meeting.id, from: "Me", to: "Ana")
        #expect(try !db.replaceSegments(renamedSnapshot, with: [mic("hola")]))
        #expect(try db.fetchSegments(meetingID: meeting.id).map(\.speaker) == ["Ana"])
    }
}
