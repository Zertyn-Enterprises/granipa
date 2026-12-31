import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct OrganizerMigrationTests {
    @Test func upgradePreservesWorkspaceAndCascadesOnlyDeletedMeetingState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("library.sqlite").path
        let queue = try DatabaseQueue(path: path)
        try AppDatabase.migrator.migrate(queue, upTo: "v15-note-workspace")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO folder(id, name, position) VALUES ('project', 'Planning', 0);
                INSERT INTO meeting(id, title, createdAt, language, status, notesMarkdown, actionItemsJSON, folderID)
                VALUES ('source', 'Weekly', CURRENT_TIMESTAMP, 'en-US', 'ready', 'Discuss budget',
                        '[{"text":"Send report","done":false}]', 'project'),
                       ('note', 'Brief', CURRENT_TIMESTAMP, 'en-US', 'ready', '## Decisions', NULL, 'project');
                INSERT INTO personalTask(id, createdAt, content, folderID)
                VALUES ('task', CURRENT_TIMESTAMP, '{"text":"Prepare slides"}', 'project');
                INSERT INTO noteInfo(id, pinned, archived, tags, updatedAt)
                VALUES ('note', 1, 0, '["finance"]', CURRENT_TIMESTAMP);
                INSERT INTO noteLink(noteID, meetingID) VALUES ('note', 'source');
                INSERT INTO noteVersion(id, noteID, title, markdown, savedAt)
                VALUES ('version', 'note', 'Draft', 'First draft', CURRENT_TIMESTAMP);
                """)
        }

        func workspace(_ queue: DatabaseQueue) throws -> [[Row]] {
            try queue.read { db in
                try ["meeting", "folder", "personalTask", "noteInfo", "noteLink", "noteVersion"].map {
                    try Row.fetchAll(db, sql: "SELECT * FROM \($0) ORDER BY 1")
                }
            }
        }
        let original = try workspace(queue)
        _ = try AppDatabase(writer: queue)
        let states = "SELECT meetingID, payload FROM organizerState ORDER BY meetingID"
        let initial = try queue.read { try Row.fetchAll($0, sql: states) }
        #expect(initial.isEmpty)
        let insert = "INSERT INTO organizerState(meetingID, payload) VALUES (?, ?)"
        try queue.write { db in
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: insert, arguments: ["source", nil])
            }
            try db.execute(sql: insert, arguments: ["source", "{}"])
            try db.execute(sql: insert, arguments: ["note", "{}"])
            #expect(throws: DatabaseError.self) {
                try db.execute(sql: insert, arguments: ["source", "{}"])
            }
        }
        try queue.close()

        let reopened = try DatabaseQueue(path: path)
        let database = try AppDatabase(writer: reopened)
        #expect(try workspace(reopened) == original)
        let restored = try reopened.read { try Row.fetchAll($0, sql: states) }
        let noteState: Row = ["meetingID": "note", "payload": "{}"]
        let sourceState: Row = ["meetingID": "source", "payload": "{}"]
        #expect(restored == [noteState, sourceState])
        try database.deleteMeeting(id: "source")
        let remaining = try reopened.read { try Row.fetchAll($0, sql: states) }
        #expect(remaining == [noteState])
        try reopened.close()
    }
}
