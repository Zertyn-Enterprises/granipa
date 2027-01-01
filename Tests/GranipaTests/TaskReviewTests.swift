import Foundation
import GRDB
import Testing
@testable import Granipa

@Suite @MainActor struct TaskReviewTests {
    @Test func missedDeliveryAndPendingCheckInAreDifferentAndReviewDoesNotMoveDeadlines() async throws {
        let today = TaskDay(.now)
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Kickoff", language: "es")
        meeting.createdAt = today.adding(days: -12).date
        meeting.startedAt = meeting.createdAt
        meeting.actionItemsJSON = try PlannedTask.encode([
            .init(text: "Deliver files", owner: "Sam", due: today.adding(days: -2), followUp: today.adding(days: 3)),
            .init(text: "Send quote", owner: "Lea", due: today.adding(days: 2), followUp: today.adding(days: -3)),
            .init(text: "Enviar el informe mañana", owner: "Yo"),
            .init(text: "Publish if approved by Monday", owner: "Ana", note: "Private"),
            .init(text: "Future", owner: "Ana", followUp: today.adding(days: 2)),
            .init(text: "Complete", owner: "Sam", done: true, due: today.adding(days: -10))
        ])
        try db.save(meeting)
        let app = AppState(database: db)
        let fresh = try app.saveTask(.init(text: "New work", owner: "You"), meetingID: meeting.id)
        let review = app.taskReview(today: today, interval: 7)
        #expect(review.items[fresh]?.reason == nil)
        #expect(review.counts == [.overdue: 1, .followUp: 1, .dateHint: 1, .stale: 1])
        let hint = try #require(review.items[.meeting(meeting.id, 2)]?.hint)
        #expect(hint.day == today.adding(days: -11))
        #expect(TaskDateHint.find("Deliver tomorrow or by Friday", from: today) == nil)
        #expect(TaskDateHint.find("Send by 2028-02-29", from: today)?.day.iso == "2028-02-29")
        let december = try #require(TaskDay(iso: "2026-12-28"))
        #expect(TaskDateHint.find("Enviar el 3 de enero", from: december)?.day.iso == "2027-01-03")
        #expect(TaskDateHint.find("Send by January 3, 2027", from: december)?.day.iso == "2027-01-03")
        #expect(TaskDateHint.find("Enviar el 31 de febrero", from: december) == nil)
        let api = WorkspaceAPI(app: app, access: .readWrite)
        let list = try #require(WorkspaceTool.all.first { $0.name == "list_tasks" })
        let response = await api.call(list, fields: ["scope": "review"])
        let object = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let rows = try #require(object["items"] as? [[String: Any]])
        #expect(rows.compactMap { $0["reason"] as? String } == ["overdue","followUp","dateHint","stale"])
        #expect(!String(decoding: response.body, as: UTF8.self).contains("Private"))
        let patch = try #require(WorkspaceTool.all.first { $0.name == "update_task" })
        for row in rows {
            let args: [String: Any] = ["id": try #require(row["id"]), "revision": try #require(row["revision"]), "reviewed": true]
            let saved = await api.call(patch, fields: args)
            #expect(saved.status == 200)
            let replay = await api.call(patch, fields: args)
            #expect(replay.status == 409)
        }
        let reopened = AppState(database: db)
        #expect(reopened.taskReview(today: today, interval: 7).counts == [.overdue: 1])
        #expect(reopened.taskCatalog[.meeting(meeting.id, 1)]?.task.due == today.adding(days: 2))
        #expect(reopened.taskCatalog[.meeting(meeting.id, 2)]?.task.due == nil)
        #expect(reopened.taskReview(today: today.adding(days: 7), interval: 7).items[.meeting(meeting.id, 3)]?.reason == .stale)
    }

    /// Wednesday, March 15, 2028.
    private static let wednesday = TaskDay(iso: "2028-03-15")!

    @Test(arguments: [
        "Enviar la muestra el lunes o martes", "Enviar la muestra el lunes/martes",
        "Send the sample by Friday or Monday", "Monday's summary, send it by Friday",
        "Preparar la reunión del lunes para mañana", "Enviar hoy o el 20",
        "Enviar la muestra el 20 o 21 de marzo", "Enviar la muestra el 20 o el 21 de marzo",
        "Enviar la muestra del 20 al 22 de marzo", "Enviar la muestra el 20-21 de marzo",
        "Enviar la muestra el 20 de marzo o el 21", "Enviar la muestra el 20 de marzo o 21",
        "Enviar la muestra el 20 o el viernes",
        "Send the sample by March 20 or 21", "Send the sample by March 20-21",
        "Send the sample by March 20 or the 21st, please", "Send it on the 20th or by Friday",
        "Send the sample by Friday or 20 March", "Send the sample by Friday or 20 May",
        "Send the sample by Friday or Mar 20", "Enviar la muestra mañana o el 20/3",
        "Send the sample tonight or tomorrow", "Enviar la muestra esta noche o mañana",
    ])
    func twoDaysInTheTextSuggestNone(text: String) {
        #expect(TaskDateHint.find(text, from: Self.wednesday) == nil)
    }

    @Test(arguments: [
        ("Enviar la muestra el lunes", "2028-03-20"), ("Send 2 or 3 samples by Friday", "2028-03-17"),
        ("Send the 2nd draft by Friday", "2028-03-17"), ("Ship the 2nd and 3rd versions by Friday", "2028-03-17"),
        ("Send by Friday the 17th", "2028-03-17"), ("Send by Friday (3/17/2028)", "2028-03-17"),
        ("Send on Friday, Mar 17", "2028-03-17"), ("Send it Monday March 20", "2028-03-20"),
        ("Send the report by March 20 and 3 samples", "2028-03-20"), ("Send by March 20 to 10 people", "2028-03-20"),
        ("Send by March 20, 2028", "2028-03-20"), ("The 2 may be sent by Friday", "2028-03-17"),
        ("Llamar a Domingo el viernes", "2028-03-17"), ("Enviar mañana el 50% del pedido", "2028-03-16"),
        ("Reunión a las 12, 20 de marzo", "2028-03-20"), ("Fase 2 - 20 de marzo", "2028-03-20"),
        ("Llamar el viernes de 10 a 12", "2028-03-17"), ("Enviar hoy, esta tarde", "2028-03-15"),
        ("Puntuar del 1 al 10 para el viernes", "2028-03-17"), ("Enviar el informe en 3 días", "2028-03-18"),
        ("Enviar el 20 de marzo de 2028 la factura 18", "2028-03-20"),
        ("Enviar el 2.º borrador mañana", "2028-03-16"), ("Revisar la 3.ª versión y el 2.º borrador mañana", "2028-03-16"),
        ("Enviar el 20 de marzo o 21 muestras o ninguna", "2028-03-20"),
    ])
    func oneDayInTheTextIsStillSuggested(text: String, day: String) {
        #expect(TaskDateHint.find(text, from: Self.wednesday)?.day.iso == day)
    }

    @Test func laterMentionIsReadOnlyAndProjectSelectionRequiresFreshSources() async throws {
        let today = TaskDay(.now)
        let db = try AppDatabase(writer: DatabaseQueue())
        var first = Meeting.new(title: "Copper Atlas production", language: "es")
        first.createdAt = today.adding(days: -16).date
        first.startedAt = first.createdAt
        first.actionItemsJSON = try PlannedTask.encode([.init(text: "Enviar presupuesto anual", owner: "Ana")])
        try db.save(first)
        var second = Meeting.new(title: "Copper Atlas planning", language: "es")
        second.startedAt = second.createdAt
        try db.save(second)
        try db.save(TranscriptSegment.new(meetingID: second.id, channel: .system, speaker: "Ana",
            text: "Ya envié el presupuesto anual.", startSeconds: 12, endSeconds: 13, isFinal: true))
        let app = AppState(database: db)
        let group = try #require(app.organizerSnapshot.projectSuggestions().first)
        #expect(group.name == "Copper Atlas")
        await app.checkTaskHistory()
        let info = try #require(app.taskReview(today: today).items[.meeting(first.id, 0)])
        #expect(info.reason == .delivery && info.mention?.evidence.seconds == 12)
        #expect(try db.organizerStates().isEmpty)
        #expect(app.taskCatalog.openCount == 1)
        let all: Set<String> = [first.id, second.id]
        second.title = "Renamed externally"
        try db.save(second)
        #expect(throws: WorkspaceFailure.self) { try app.applyProjectSuggestion(group, name: "Atlas", selected: all) }
        #expect(try db.fetchFolders().isEmpty)
        #expect(try db.fetchMeeting(id: first.id)?.folderID == nil)
        try app.applyProjectSuggestion(group, name: "Atlas", selected: [first.id])
        let project = try #require(try db.fetchFolders().first)
        #expect(try db.fetchMeeting(id: second.id)?.folderID == nil)
        #expect(app.taskCatalog[.meeting(first.id, 0)]?.folderID == project.id)
        #expect(app.taskReview(today: today).items[.meeting(first.id, 0)]?.reason == .stale)
    }

    @Test func agentCanOnlyConfirmCurrentDeliveryAndDoesNotCloseSimilarWork() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var first = Meeting.new(title: "Kickoff", language: "es")
        first.createdAt = TaskDay(.now).adding(days: -16).date
        first.startedAt = first.createdAt
        first.actionItemsJSON = try PlannedTask.encode([
            .init(text: "Enviar presupuesto anual", owner: "Ana"),
            .init(text: "Revisar el catálogo digital 2026", owner: "Eva")
        ])
        try db.save(first)
        var second = Meeting.new(title: "Updates", language: "es")
        second.startedAt = second.createdAt
        second.actionItemsJSON = try PlannedTask.encode([
            .init(text: "Catálogo digital 2026, revisar", owner: "Eva"),
            .init(text: "Revisar catálogo digital 2027", owner: "Eva"),
            .init(text: "Revisar catálogo digital 2026", owner: "Sam")
        ])
        try db.save(second)
        try db.save(TranscriptSegment.new(meetingID: second.id, channel: .system, speaker: "Ana",
            text: "Ya envié el presupuesto anual.", startSeconds: 12, endSeconds: 13, isFinal: true))
        let app = AppState(database: db)
        let review = app.taskReview(today: TaskDay(.now))
        #expect(review.counts[.duplicate] == 1)
        #expect(review.items[.meeting(second.id, 0)]?.duplicate == .meeting(first.id, 1))
        let repeated = try #require(app.taskCatalog[.meeting(second.id, 0)])
        app.editTask(repeated) { $0.reviewWith = .meeting(first.id, 1) }
        let later = TaskDay(.now).adding(days: 10)
        let grouped = AppState(database: db).taskReview(today: later, interval: 7)
        #expect(grouped.items[repeated.id]?.reason == nil)
        #expect(grouped.items[.meeting(first.id, 1)]?.repeats == [repeated.id])
        app.editTask(repeated) { $0.due = TaskDay(.now) }
        #expect(app.taskReview(today: later).items[repeated.id]?.reason == .overdue)
        let api = WorkspaceAPI(app: app, access: .readWrite)
        let get = try #require(api.tools.first { $0.name == "get_meeting" })
        let decide = try #require(api.tools.first { $0.name == "review_meeting" })
        func read() async throws -> [String: Any] {
            let response = await api.call(get, fields: ["id": second.id])
            return try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        }
        let before = try await read()
        var args: [String: Any] = ["id": second.id, "decision": "scan", "revision": try #require(before["revision"]),
                                  "reviewRevision": try #require(before["reviewRevision"])]
        let scan = await api.call(decide, fields: args)
        #expect(scan.status == 200)
        let after = try await read()
        let org = try #require(after["organizer"] as? [String: Any])
        let matches = try #require(org["followUps"] as? [[String: Any]])
        let delivery = try #require(matches.first { $0["possibleDelivery"] as? Bool == true })
        args["decision"] = "confirmDelivery"
        args["taskID"] = delivery["taskID"]
        args["taskRevision"] = delivery["taskRevision"]
        let stale = await api.call(decide, fields: args)
        #expect(stale.status == 409 && app.taskCatalog.openCount == 5)
        args["reviewRevision"] = after["reviewRevision"]
        let accepted = await api.call(decide, fields: args)
        #expect(accepted.status == 200)
        let reopened = AppState(database: db)
        #expect(reopened.taskCatalog.openCount == 4)
        #expect(reopened.taskCatalog[.meeting(first.id, 0)]?.task.done == true)
    }
}
