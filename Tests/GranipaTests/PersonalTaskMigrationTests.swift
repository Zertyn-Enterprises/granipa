import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct PersonalTaskMigrationTests {
    @Test func upgradeKeepsMeetingTasksSeparateFromPersonalTasksAcrossReopens() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("library.sqlite").path
        let queue = try DatabaseQueue(path: path)
        try AppDatabase.migrator.migrate(queue, upTo: "v13-search-keys")
        var meeting = Meeting.new(title: "Planificación", language: "es-ES")
        meeting.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        meeting.notesMarkdown = "Revisamos el presupuesto anual."
        meeting.actionItemsJSON = """
            [
              {"text":"Enviar informe","owner":"Ana","done":false},
              {"text":"Revisar cifras","done":true}
            ]
            """
        try queue.write { db in try meeting.insert(db) }

        let db = try AppDatabase(writer: queue)
        #expect(try db.fetchMeetings() == [meeting])
        #expect(try db.searchMeetings(query: "presup") == [meeting])
        #expect(try db.fetchPersonalTasks().isEmpty)

        let task = PersonalTask(
            id: UUID().uuidString, createdAt: Date(timeIntervalSince1970: 1_700_001_000),
            content: PlannedTask(text: "Preparar agenda", owner: nil, done: false))
        try db.save(task)
        try queue.close()

        let reopenedQueue = try DatabaseQueue(path: path)
        let reopened = try AppDatabase(writer: reopenedQueue)
        #expect(try reopened.fetchPersonalTasks() == [task])
        #expect(try reopened.fetchMeetings() == [meeting])
        try reopenedQueue.close()
    }
}
