import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct TaskWorkspaceTests {
    @Test @MainActor func deletingSeveralTasksIsUndoableAndSurvivesNewNotes() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Kickoff", language: "en-US")
        meeting.actionItemsJSON = try PlannedTask.encode(["Send draft", "Book room", "Call Ana"].map { .init(text: $0, owner: "You") })
        try db.save(meeting)
        let app = AppState(database: db)
        try app.saveTask(PlannedTask(text: "Buy paper", owner: "You"))
        let all = app.taskCatalog.entries
        let chosen = all.filter { ["Send draft", "Book room", "Buy paper"].contains($0.task.text) }

        #expect(app.editTasks(chosen, verb: "deleted") { $0.deletedAt = .now })
        let left = try #require(AppState(database: db).taskCatalog.entries.first)
        #expect(app.taskCatalog.entries == [left] && left.id == .meeting(meeting.id, 2))
        #expect(app.taskCatalog.openCount == 1 && app.taskCatalog.count(for: meeting.id) == 1)
        #expect(chosen.allSatisfy { app.taskCatalog[$0.id] == nil })

        var refreshed = try #require(try db.fetchMeeting(id: meeting.id))
        #expect(ActionItem.decodeList(from: refreshed.actionItemsJSON).map(\.text) == ["Call Ana"])
        try refreshed.mergeProposedTasks([ActionItem(text: "Send draft", owner: "You")])
        #expect(ActionItem.decodeList(from: refreshed.actionItemsJSON).count == 1)

        app.undoTasks()
        #expect(app.taskUndo == nil && app.loadError == nil)
        #expect(app.taskCatalog.entries == all)
        #expect(app.appendActionItems([ActionItem(text: "Send draft", owner: "You")], toMeetingID: meeting.id) == 0)
        app.editTasks(chosen, verb: "deleted") { $0.deletedAt = .now }
        #expect(app.appendActionItems([ActionItem(text: "Send draft", owner: "You")], toMeetingID: meeting.id) == 1)
    }

    /// The notes have called the person this in real meetings.
    @Test func aTaskForTheUserIsMine() {
        #expect(["Usuario", "the user", "Tú"].allSatisfy { TaskOwner($0) == .mine })
    }

    @Test @MainActor func aBulkChangeIsAllOrNothing() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let first = Meeting.new(title: "One", language: "en-US"), second = Meeting.new(title: "Two", language: "en-US")
        try db.save(first)
        try db.save(second)
        let app = AppState(database: db)
        for id in [first.id, second.id] { try app.saveTask(PlannedTask(text: "Send draft", owner: "Ana"), meetingID: id) }
        let entries = app.taskCatalog.entries
        app.editTask(entries[1]) { $0.important = true }
        let before = app.taskCatalog.entries
        #expect(!app.editTasks(entries, verb: "assigned") { $0.owner = "You" })
        #expect(app.taskCatalog.entries == before && AppState(database: db).taskCatalog.entries == before)
        app.loadError = nil
        #expect(app.editTasks(before, verb: "assigned") { $0.owner = "You" })
        #expect(app.taskCatalog.entries.allSatisfy { $0.owner == .mine && $0.task.original?.owner == "Ana" })
    }

    @Test @MainActor func quickActionsSurviveRegroupingAndRejectAReplacedTask() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Kickoff", language: "en-US")
        try db.save(meeting)
        let app = AppState(database: db)
        for sourceID in [meeting.id, nil] {
            let id = try app.saveTask(PlannedTask(text: "Prepare proposal", owner: "You"), meetingID: sourceID)
            let visible = try #require(app.taskCatalog.entries.first { $0.id == id })
            // These events can arrive before SwiftUI has rebuilt the moved row.
            app.editTask(visible) { $0.inMyDay = $0.inMyDay != true }
            app.editTask(visible) { $0.important = $0.important != true }
            let today = TaskDay(.now)
            app.editTask(visible) { $0.due = today }
            #expect(app.loadError == nil)
            let saved = try #require(AppState(database: db).taskCatalog.entries.first { $0.id == id })
            #expect(saved.task.important == true && saved.task.inMyDay == true && saved.task.due == today)
            app.editTask(visible) { $0.important = $0.important != true }
            let current = try #require(app.taskCatalog.entries.first { $0.id == id })
            #expect(current.task.important == false && current.task.inMyDay == true && current.task.due == today)
            var replacement = current.task
            replacement.text = "Different commitment"
            try app.saveTask(replacement, replacing: current)
            app.editTask(visible) { $0.toggle() }
            #expect(app.loadError != nil)
            app.loadError = nil
            let after = try #require(AppState(database: db).taskCatalog.entries.first { $0.id == id })
            #expect(after.task.text == replacement.text && after.task.done != true)
        }
    }

    @Test @MainActor func editedCommitmentSurvivesEnhancementAndReopensWithoutPublishingPrivateFields() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Kickoff", language: "es-ES")
        meeting.actionItemsJSON = #"[{"text":"Send draft","owner":"You"}]"#
        try db.save(meeting)
        let app = AppState(database: db)
        let entry = try #require(app.taskCatalog.entries.first)
        var planned = entry.task
        planned.owner = "Ana"
        planned.text = "Send approved draft"
        planned.important = true
        planned.followUp = TaskDay(.now)
        planned.note = "Ask for the internal version"
        try app.saveTask(planned, replacing: entry)
        #expect(throws: TaskEditError.self) { try app.saveTask(entry.task, replacing: entry) }
        app.toggleActionItem(meetingID: meeting.id, index: 0)

        var refreshed = try #require(try db.fetchMeeting(id: meeting.id))
        try refreshed.mergeProposedTasks([
            ActionItem(text: "Send  draft.", owner: "Tú"),
            ActionItem(text: "Send approved draft", owner: "Ana"),
            ActionItem(text: "Send approved draft", owner: "Sam")
        ])
        try db.save(refreshed)
        let reloaded = AppState(database: db)
        let rows = reloaded.taskCatalog.entries
        #expect(rows.count == 2)
        let first = try #require(rows.first)
        #expect(first.task.done == true)
        #expect(first.task.completedAt != nil)
        #expect(first.task.note == planned.note)
        #expect(first.task.important == true)
        #expect(first.task.followUp == planned.followUp)
        #expect(first.task.owner == "Ana")
        #expect(reloaded.taskCatalog.openCount == 1)
        let dto = try JSONEncoder().encode(MeetingDetailDTO(refreshed))
        let json = try #require(JSONSerialization.jsonObject(with: dto) as? [String: Any])
        let actions = try #require(json["actionItems"] as? [[String: Any]])
        #expect(actions.count == 2)
        #expect(Set(actions[0].keys) == ["text", "owner", "done"])
        #expect(actions[0]["text"] as? String == planned.text)
        reloaded.editTask(first) { $0.toggle() }
        #expect(reloaded.taskCatalog.openCount == 2)
        #expect(reloaded.taskCatalog.entries.first?.task.completedAt == nil)
    }

    @Test func regenerationNeverDiscardsUnmatchedDecisionsOrUnreadableHistory() throws {
        var meeting = Meeting.new(title: "Plan", language: "en-US")
        meeting.actionItemsJSON = #"[{"text":"Send the quote","owner":"Ana","done":true}]"#
        try meeting.mergeProposedTasks([ActionItem(text: "Email the proposal", owner: "Ana")])
        let tasks = try PlannedTask.read(meeting.actionItemsJSON)
        #expect(tasks.first?.text == "Send the quote")
        #expect(tasks.first?.done == true)
        #expect(tasks.last?.text == "Email the proposal")
        #expect(tasks.last?.done != true)

        let malformed = #"[{"text":null}]"#
        meeting.actionItemsJSON = malformed
        #expect(throws: DecodingError.self) {
            try meeting.mergeProposedTasks([ActionItem(text: "Send quote", owner: "Ana")])
        }
        #expect(meeting.actionItemsJSON == malformed)
    }

    @Test @MainActor func scheduleAndFollowUpsCombinePersonalAndMeetingTasksAndRespectFilters() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let folder = Folder.new(name: "Studio", team: nil)
        try db.save(folder)
        var meeting = Meeting.new(title: "Design review", language: "en-US")
        meeting.folderID = folder.id
        try db.save(meeting)
        let app = AppState(database: db)
        let now = Date()
        let today = TaskDay(now)
        let later = TaskDay(now.addingTimeInterval(172_800))
        let past = TaskDay(now.addingTimeInterval(-172_800))
        try app.saveTask(PlannedTask(text: "My list", owner: "Me", important: true, inMyDay: true))
        try app.saveTask(PlannedTask(text: "Review files", owner: "Tú", due: today), meetingID: meeting.id)
        try app.saveTask(PlannedTask(text: "Brief", owner: "Ana", due: later, followUp: past), meetingID: meeting.id)
        try app.saveTask(PlannedTask(text: "Quote", owner: "ana", due: later))
        try app.saveTask(PlannedTask(text: "Unknown", owner: nil), meetingID: meeting.id)
        try app.saveTask(PlannedTask(text: "Closed", owner: "Me", done: true))
        let all = AppState(database: db).taskCatalog
        let mine = TaskFilters().results(in: all.entries, today: today)
        #expect(mine.counts == [.mine: 2, .waiting: 2, .unassigned: 1, .triage: 1, .completed: 1, .open: 5, .day: 3])
        #expect(mine.sections.flatMap(\.rows).map(\.task.text) == ["Review files", "My list"])
        let triage = TaskFilters(scope: .triage).results(in: all.entries, today: today)
        #expect(triage.sections.map(\.title) == ["No owner"])
        #expect(triage.sections.flatMap(\.rows).map(\.task.text) == ["Unknown"])
        var waiting = TaskFilters(scope: .waiting)
        #expect(waiting.results(in: all.entries, today: today).sections.count == 1)
        let agenda = TaskFilters(scope: .day).results(in: all.entries, today: today)
        #expect(agenda.sections.flatMap(\.rows).map(\.task.text) == ["Brief", "Review files", "My list"])
        waiting.folderID = folder.id
        waiting.query = "ana design"
        let results = waiting.results(in: all.entries, today: today)
        #expect(results.sections.flatMap(\.rows).map(\.task.text) == ["Brief"])
        #expect(results.overdue == 1)
    }
}
