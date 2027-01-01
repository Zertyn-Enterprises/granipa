import Foundation
import GRDB
import Testing

@testable import Granipa

/// The history filter looks in the whole question. A saved title stops at 80
/// characters, so what the end of a long question says is only in its text.
@Suite struct AskHistoryTests {
    private static let long =
        "Going through every meeting of the last two weeks, which promises did other people make "
        + "to me that still have no date, and who should I remind about the Reunión forms?"

    private func save(_ question: String, thread: String, id: String, in db: AppDatabase) throws {
        try db.saveAskExchange(
            threadID: thread, scopeKey: AskThread.libraryScopeKey(folderID: nil), meetingID: nil,
            scopeTitle: "All meetings",
            exchange: AskExchange(
                id: id, question: question, answer: "Two.", citations: [], isStreaming: false, error: nil),
            providerID: "claude")
    }

    private func found(_ filter: String, in db: AppDatabase) throws -> Set<String> {
        let threads = try db.fetchLibraryAskThreads(limit: AskHistory.limit)
        let questions = try db.fetchAskQuestions(threadIDs: threads.map(\.id))
        return Set(AskHistory.matching(filter, in: threads, questions: questions).map(\.id))
    }

    @Test func findsAWordFromTheEndOfALongQuestion() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        try save(Self.long, thread: "long", id: "m1", in: db)
        try save("Which tasks are due?", thread: "short", id: "m2", in: db)
        try save("And what about the budget?", thread: "short", id: "m3", in: db)

        let title = try #require(try db.fetchLibraryAskThreads().first { $0.id == "long" }?.title)
        #expect(!title.contains("remind"))
        #expect(try found("remind", in: db) == ["long"])
        #expect(try found("  REUNION forms ", in: db) == ["long"])
        #expect(try found("budget", in: db) == ["short"])
        #expect(try found("nothing like this", in: db).isEmpty)
        #expect(try found(" ", in: db) == ["long", "short"])
    }

    /// Rows written by an earlier version: nothing in them is prepared for this.
    @Test func findsItInConversationsSavedBefore() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        let asked = Date(timeIntervalSince1970: 1_700_000_000)
        try db.writer.write { db in
            for index in 0..<100 {
                let question = index == 99 ? Self.long : "Question number \(index)"
                try db.execute(
                    sql: "INSERT INTO askThread VALUES (?, 'library:all', NULL, ?, 'All meetings', ?, ?)",
                    arguments: ["t\(index)", String(question.prefix(80)) + "…", asked, asked - Double(index)])
                try db.execute(
                    sql: """
                        INSERT INTO askMessage (id, threadID, question, answer, createdAt)
                        VALUES (?, ?, ?, 'Two.', ?)
                        """,
                    arguments: ["m\(index)", "t\(index)", question, asked])
            }
        }
        #expect(try found("remind", in: db) == ["t99"])
    }

    @Test func theTitleStandsInUntilTheQuestionsAreRead() throws {
        let db = try AppDatabase(writer: try DatabaseQueue())
        try save(Self.long, thread: "long", id: "m1", in: db)
        let threads = try db.fetchLibraryAskThreads()
        #expect(AskHistory.matching("promises", in: threads, questions: [:]).count == 1)
        #expect(AskHistory.matching("all meetings", in: threads, questions: [:]).count == 1)
    }
}
