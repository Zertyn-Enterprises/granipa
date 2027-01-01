import Foundation
import GRDB
import Testing

@testable import Granipa

@MainActor
@Suite struct MeetingOrganizerTests {
    private func recording(_ title: String, project: Folder? = nil, series: String? = nil, age: Double = 0) -> Meeting {
        var item = Meeting.new(title: title, language: "es")
        item.createdAt = Date(timeIntervalSince1970: 1_800_000_000 - age)
        item.startedAt = item.createdAt
        item.calendarEventID = series
        item.folderID = project?.id
        return item
    }

    @Test func recurringCallFilesNotesAndFindsDeliveryWithoutClosingTask() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let project = Folder.new(name: "Robotics", team: nil)
        try db.save(project)
        var first = recording("Partnership", project: project, series: "event#123", age: 90000)
        first.actionItemsJSON = try PlannedTask.encode([
            PlannedTask(text: "Enviar presupuesto anual", owner: "Hans", note: "Privado"),
            PlannedTask(text: "Enviar propuesta comercial", owner: "Hans")
        ])
        try db.save(first)
        let current = recording("Follow-up", series: "event#234")
        try db.save(current, organization: OrganizerState(meetingID: current.id))
        let app = AppState(database: db)
        let brief = WorkspaceNote(title: "Plan editorial", markdown: "Original", projectID: project.id,
                                  info: NoteInfo(id: UUID().uuidString, updatedAt: .now), meetingIDs: [])
        try app.storeNote(brief, previous: nil)
        for (index, line) in ["Ya envié el presupuesto anual.", "No he enviado la propuesta comercial.",
                              "Revisamos el plan editorial."].enumerated() {
            try db.save(TranscriptSegment.new(meetingID: current.id, channel: .system, speaker: "Hans", text: line,
                startSeconds: 30 + Double(index), endSeconds: 31 + Double(index), isFinal: true))
        }
        try await app.organizeMeeting(current.id, mode: .automatic)
        let reopened = AppState(database: db)
        #expect(try db.fetchMeeting(id: current.id)?.folderID == project.id)
        #expect(reopened.note(brief.id)?.meetingIDs == [current.id])
        #expect(reopened.taskCatalog.openCount == 2)
        let findings = try #require(reopened.organizerStates[current.id]?.payload)
        let workspace = WorkspaceAPI(app: reopened, access: .readOnly)
        let endpoint = try #require(WorkspaceTool.all.first { $0.name == "get_meeting" })
        let response = await workspace.call(endpoint, fields: ["id": current.id])
        let content = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let review = try #require(content["organizer"] as? [String: Any])
        #expect(content["needsReview"] as? Bool == true)
        #expect((review["followUps"] as? [[String: Any]])?.count == 2)
        #expect(!String(decoding: response.body, as: UTF8.self).contains("Privado"))
        let delivery = try #require(findings.followUps.first { $0.possibleDelivery })
        #expect(findings.followUps.count == 2)
        #expect(findings.followUps.filter(\.possibleDelivery).count == 1)
        #expect(delivery.seconds == 30)
        try await reopened.reviewOrganization(.resolve(delivery, completed: true), for: current.id)
        let saved = try PlannedTask.read(db.fetchMeeting(id: first.id)?.actionItemsJSON)
        #expect(saved[0].done == true && saved[0].note == "Privado")
        #expect(saved[1].done != true)
        try await reopened.organizeMeeting(current.id, mode: .automatic)
        #expect(reopened.organizerStates[current.id]?.payload.followUps.count == 1)
        let manual = WorkspaceNote(title: "Manual", markdown: "", projectID: project.id,
                                   info: NoteInfo(id: UUID().uuidString, updatedAt: .now), meetingIDs: [current.id])
        try reopened.storeNote(manual, previous: nil)
        try await reopened.reviewOrganization(.file(nil), for: current.id)
        let final = AppState(database: db)
        #expect(try db.fetchMeeting(id: current.id)?.folderID == nil)
        #expect(final.note(brief.id)?.meetingIDs.isEmpty == true)
        #expect(final.note(manual.id)?.meetingIDs == [current.id])
        #expect(final.note(brief.id)?.markdown == "Original")
    }

    @Test func briefReferenceToLongTaskOnlySuggestsReviewForItsOwner() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var earlier = recording("Planning", age: 3600)
        let text = "Prepare the annual partnership budget including projections for the regional departments and supplier contracts"
        earlier.actionItemsJSON = try PlannedTask.encode([
            PlannedTask(text: text, owner: "Alex"),
            PlannedTask(text: text, owner: "Camila")
        ])
        try db.save(earlier)
        let current = recording("Check-in")
        try db.save(current)
        try db.save(TranscriptSegment.new(meetingID: current.id, channel: .system, speaker: "Alex",
            text: "I sent the annual partnership budget.", startSeconds: 50, endSeconds: 52, isFinal: true))
        let app = AppState(database: db)
        try await app.organizeMeeting(current.id, mode: .review, requested: true)
        let matches = try #require(app.organizerReviews[current.id]?.payload.followUps)
        #expect(matches.map(\.id) == [.meeting(earlier.id, 0)])
        #expect(matches.first?.seconds == 50)
        #expect(matches.first?.possibleDelivery == false)
    }

    @Test func ambiguityAndHistoricalScansNeverFileSilently() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let studio = Folder.new(name: "Studio", team: nil)
        let robot = Folder.new(name: "RoboStrategy", team: nil)
        try db.save(studio)
        try db.save(robot)
        let mixed = recording("Studio + RoboStrategy", age: 7200)
        let clear = recording("Robo Strategy launch", age: 3600)
        let old = recording("Studio launch", age: 1800)
        let assigned = recording("RoboStrategy roadmap", project: studio)
        for item in [mixed, clear, assigned] {
            try db.save(item, organization: OrganizerState(meetingID: item.id))
        }
        try db.save(old)
        let app = AppState(database: db)
        for item in [mixed, clear, old, assigned] { try await app.organizeMeeting(item.id, mode: .automatic) }
        #expect(try db.fetchMeeting(id: clear.id)?.folderID == robot.id)
        #expect(try db.fetchMeeting(id: assigned.id)?.folderID == studio.id)
        #expect(try db.fetchMeeting(id: mixed.id)?.folderID == nil)
        #expect(try db.fetchMeeting(id: old.id)?.folderID == nil)
        #expect(app.organizerStates[mixed.id]?.payload.projects.count == 2)
        try await app.reviewOrganization(.file(studio.id), for: mixed.id)
        #expect(try db.fetchMeeting(id: mixed.id)?.folderID == studio.id)
        app.moveMeeting(meetingID: clear.id, toFolder: nil)
        try await app.organizeMeeting(clear.id, mode: .automatic, requested: true)
        #expect(app.organizerStates[clear.id]?.payload.projects.isEmpty == true)
    }

    @Test func changedEvidenceCannotCompleteAPersonalTask() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let project = Folder.new(name: "Product", team: nil)
        try db.save(project)
        let meeting = recording("Launch", project: project)
        try db.save(meeting, organization: OrganizerState(meetingID: meeting.id))
        let task = PersonalTask(id: UUID().uuidString, createdAt: meeting.createdAt.addingTimeInterval(-3600),
                                content: PlannedTask(text: "Send revised partner proposal", owner: "Sam"),
                                folderID: project.id)
        try db.save(task)
        var segment = TranscriptSegment.new(meetingID: meeting.id, channel: .system, speaker: "Sam",
                                            text: "I sent the revised partner proposal.",
                                            startSeconds: 54, endSeconds: 58, isFinal: true)
        try db.save(segment)
        let app = AppState(database: db)
        try await app.organizeMeeting(meeting.id, mode: .automatic)
        let evidence = try #require(app.organizerReviews[meeting.id]?.payload.followUps.first)
        segment.speaker = "Robin"
        try db.save(segment)
        do {
            try await app.reviewOrganization(.resolve(evidence, completed: true), for: meeting.id)
            Issue.record("A speaker correction must invalidate the old evidence.")
        } catch WorkspaceFailure.conflict {}
        #expect(try db.fetchPersonalTasks() == [task])
        #expect(try db.organizerStates()[meeting.id]?.payload.followUps == [evidence])
        try await app.reviewOrganization(.resolve(evidence, completed: false), for: meeting.id)
        #expect(app.organizerReviews.isEmpty)
    }

    @Test func realPipelineUsesCalendarSeriesWithNoLLMInput() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let project = Folder.new(name: "Publishing", team: nil)
        try db.save(project)
        let older = recording("Old", project: project, series: "series#100", age: 1200)
        var source = recording("New", series: "series#200")
        source.status = .processing
        try db.save(older)
        try db.save(source, organization: OrganizerState(meetingID: source.id))
        let app = AppState(database: db)
        let processor = MeetingProcessor(database: db,
            host: .init(update: { try app.persist($0, in: db) }, folder: { app.folder(for: $0) },
                        reportError: { app.loadError = $0 },
                        onOrganize: { id, complete in
                            do { try await app.organizeMeeting(id, mode: complete ? .automatic : .review) }
                            catch { app.loadError = error.localizedDescription }
                        }), transcriptBackups: { _ in nil })
        await processor.process(meetingID: source.id, source: .live { .init(usedMuseForSystem: true) })
        let saved = try #require(try db.fetchMeeting(id: source.id))
        #expect(saved.status == .ready && saved.folderID == project.id)
        #expect(app.loadError == nil)
    }
}
