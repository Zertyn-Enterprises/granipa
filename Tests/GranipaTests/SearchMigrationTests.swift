import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct SearchMigrationTests {
    @Test func editedLibrarySurvivesUpgradeAndSubsequentReindexing() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v12-ask-history")
        var meeting = Meeting.new(title: "Planificación", language: "es-ES")
        meeting.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        var segment = TranscriptSegment.new(
            meetingID: meeting.id, channel: .system, speaker: "Them", text: "Presupuesto",
            startSeconds: 2, endSeconds: 3, isFinal: true,
            words: [TranscriptWord(text: "Presupuesto", start: 2, end: 3)])
        let other = Meeting.new(title: "Ventas", language: "es-ES")
        let untouched = TranscriptSegment.new(
            meetingID: other.id, channel: .system, speaker: "Them", text: "Contratos",
            startSeconds: 0, endSeconds: 1, isFinal: true)

        // Editing the first rows after another insert puts v12's search entries
        // in a different order from their source records.
        try queue.write { db in
            var draft = meeting
            draft.title = "Borrador"
            var partial = segment
            partial.text = "Costes"
            try draft.insert(db)
            try partial.insert(db)
            try other.insert(db)
            try untouched.insert(db)
            try meeting.update(db)
            try segment.update(db)
        }

        let db = try AppDatabase(writer: queue)
        try queue.vacuum()
        #expect(try db.fetchMeeting(id: meeting.id) == meeting)
        #expect(try db.fetchSegments(meetingID: meeting.id) == [segment])
        #expect(try db.searchMeetings(query: "planific").map(\.id) == [meeting.id])
        #expect(try db.searchMeetings(query: "presup").map(\.id) == [meeting.id])

        try db.renameSpeaker(meetingID: meeting.id, from: "Them", to: "Ana")
        let hits = try db.searchMeetingHits(query: "presup")
        #expect(hits.map(\.matchedSegmentID) == [segment.id])
        #expect(hits.first?.matchedSpeaker == "Ana")

        meeting.title = "Finanzas"
        segment.speaker = "Ana"
        segment.text = "Inversión"
        segment.words = nil
        try db.save(meeting)
        try db.save(segment)
        #expect(try db.searchMeetings(query: "planific").isEmpty)
        #expect(try db.searchMeetings(query: "presup").isEmpty)
        #expect(try db.searchMeetings(query: "finanz").map(\.id) == [meeting.id])
        #expect(try db.searchMeetings(query: "invers").map(\.id) == [meeting.id])

        segment.text = "Liquidez"
        try db.replaceSegments(meetingID: meeting.id, channel: .system, with: [segment])
        #expect(try db.searchMeetings(query: "invers").isEmpty)
        #expect(try db.searchMeetings(query: "liquid").map(\.id) == [meeting.id])
        try db.deleteMeeting(id: meeting.id)
        #expect(try db.fetchSegments(meetingID: meeting.id).isEmpty)
        // Reuse both IDs so a stale match can't hide behind a missing source row.
        meeting.title = "Cierre"
        segment.text = "Balance"
        try db.save(meeting)
        try db.save(segment)
        #expect(try db.searchMeetings(query: "finanz").isEmpty)
        #expect(try db.searchMeetings(query: "liquid").isEmpty)
        #expect(try db.searchMeetings(query: "balance").map(\.id) == [meeting.id])
        #expect(try db.searchMeetings(query: "ventas").map(\.id) == [other.id])
        #expect(try db.searchMeetings(query: "contratos").map(\.id) == [other.id])
    }
}
