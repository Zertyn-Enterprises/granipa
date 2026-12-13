import Foundation
import GRDB

/// Persist the confirmation in the same transaction as the original task.
struct OrganizerConfirmation: Sendable {
    let previous: OrganizerState
    let resolved: OrganizerState
    let evidence: OrganizerState.FollowUp

    func persist(in db: Database) throws {
        let id = previous.meetingID
        guard try OrganizerState.fetchOne(db, key: id) == previous else { throw WorkspaceFailure.conflict }
        if let segmentID = evidence.segmentID {
            guard try TranscriptSegment.filter(Column("id") == segmentID && Column("meetingID") == id
                    && Column("isFinal") == true && Column("text") == evidence.evidence
                    && Column("speaker") == evidence.speaker).fetchCount(db) == 1
            else { throw WorkspaceFailure.conflict }
        } else {
            guard try Meeting.fetchOne(db, key: id)?.notesMarkdown.contains(evidence.evidence) == true
            else { throw WorkspaceFailure.conflict }
        }
        try resolved.save(db)
    }
}

extension AppDatabase {
    func organizerStates() throws -> [String: OrganizerState] {
        try writer.read { db in
            Dictionary(uniqueKeysWithValues: try OrganizerState.fetchAll(db).map { ($0.meetingID, $0) })
        }
    }

    /// The decision, provenance and any new links become visible together.
    /// No whole-record writes from a background analysis snapshot.
    func applyOrganization(_ state: OrganizerState, previous: OrganizerState?, meeting: Meeting,
                           projectID: String?, add: Set<String>, remove: Set<String>) throws {
        try writer.write { db in
            guard let stored = try Meeting.fetchOne(db, key: meeting.id),
                  stored.folderID == meeting.folderID, stored.title == meeting.title,
                  stored.notesMarkdown == meeting.notesMarkdown, stored.summary == meeting.summary,
                  try OrganizerState.fetchOne(db, key: meeting.id) == previous
            else { throw WorkspaceFailure.conflict }
            if projectID != meeting.folderID {
                try db.execute(sql: "UPDATE meeting SET folderID = ? WHERE id = ?", arguments: [projectID, meeting.id])
            }
            for id in add {
                guard let note = try Meeting.fetchOne(db, key: id), !note.isMeetingSource,
                      note.folderID == projectID, !id.isEmpty,
                      try NoteInfo.fetchOne(db, key: id)?.archived != true else { throw WorkspaceFailure.conflict }
                try NoteLink(noteID: id, meetingID: meeting.id).insert(db)
            }
            for id in remove {
                try db.execute(sql: "DELETE FROM noteLink WHERE noteID = ? AND meetingID = ?", arguments: [id, meeting.id])
            }
            try state.save(db)
        }
    }
}

extension AppState {
    /// Filter stale suggestions after a project, note or task was edited elsewhere.
    /// Keep persisted findings intact so a local edit never rewrites another item.
    func activeOrganizerReviews() -> [String: OrganizerState] {
        let pending = organizerStates.values.filter(\.hasReview)
        guard !pending.isEmpty else { return [:] }
        let items = Dictionary(uniqueKeysWithValues: meetings.map { ($0.id, $0) })
        let projects = Set(folders.map(\.id))
        let rows = taskCatalog
        var reviews: [String: OrganizerState] = [:]
        for var state in pending {
            let id = state.meetingID
            guard let meeting = items[id], meeting.status == .ready else { continue }
            state.payload.projects.removeAll { !projects.contains($0.id) }
            state.payload.linkedNotes.removeAll { noteIndex.links[$0]?.contains(id) != true }
            state.payload.suggestedNotes.removeAll { noteID in
                guard let note = items[noteID] else { return true }
                return note.folderID != meeting.folderID || noteIndex.links[noteID]?.contains(id) == true
                    || noteIndex.info[noteID]?.archived == true
            }
            state.payload.followUps.removeAll { match in
                guard let row = rows[match.id] else { return true }
                return row.folderID != meeting.folderID || !match.matches(row)
            }
            if state.hasReview { reviews[id] = state }
        }
        return reviews
    }

    var organizerSnapshot: MeetingOrganizer {
        MeetingOrganizer(meetings: meetings, projects: folders, notes: noteIndex,
                         tasks: taskCatalog.entries, history: organizerStates)
    }

    func manualOrganization(for id: String) -> OrganizerState? {
        guard var state = organizerStates[id] else { return nil }
        state.payload.manuallyFiled = true
        state.payload.projects = []
        state.payload.automaticProjectID = nil
        state.payload.suggestedNotes = []
        state.payload.followUps = []
        return state
    }

    func organizeMeeting(_ id: String, mode: OrganizerMode, requested: Bool = false) async throws {
        guard mode != .off, let db = database, !organizing.contains(id),
              let meeting = meetings.first(where: { $0.id == id }), meeting.isMeetingSource,
              meeting.status != .recording else { return }
        let prior = organizerStates[id]
        guard requested || prior?.payload.scanned != true else { return }
        let snapshot = organizerSnapshot
        let auto = !requested && mode == .automatic && prior != nil
        organizing.insert(id)
        defer { organizing.remove(id) }
        var state = try await TaskSupport.runDetached {
            let segments = try db.fetchSegments(meetingID: id, finalOnly: true, includeWords: false)
            return try snapshot.analyze(meeting, segments: segments, automatic: auto)
        }
        try Task.checkCancellation()
        guard organizerStates[id] == prior, let latest = meetings.first(where: { $0.id == id }),
              latest == meeting, folders == snapshot.projects else { throw WorkspaceFailure.conflict }
        // Never auto-file while a person is typing. Retain the match for review.
        let canWrite = auto && !pendingEdits.contains(id) && unsavedNotes[id] == nil
        if !canWrite, meeting.folderID == nil { state.payload.automaticProjectID = nil }
        let projectID = state.payload.automaticProjectID ?? meeting.folderID
        let priorLinks = Set(prior?.payload.linkedNotes ?? [])
        let candidates = Set(state.payload.linkedNotes).subtracting(priorLinks)
        var add = Set<String>()
        for noteID in candidates {
            guard noteIndex.links[noteID]?.contains(id) != true else {
                state.payload.linkedNotes.removeAll { $0 == noteID }
                continue
            }
            if canWrite, !pendingEdits.contains(noteID), unsavedNotes[noteID] == nil,
               let original = snapshot.meetings.first(where: { $0.id == noteID }),
               let note = note(noteID), note.projectID == projectID, !note.info.archived,
               note.title == original.title {
                add.insert(noteID)
            } else {
                state.payload.linkedNotes.removeAll { $0 == noteID }
                if projectID != nil { state.payload.suggestedNotes.append(noteID) }
            }
        }
        try commitOrganization(state, meeting: meeting, projectID: projectID, add: add)
    }

    private func commitOrganization(_ state: OrganizerState, meeting: Meeting, projectID: String?,
                                    add: Set<String> = [], remove: Set<String> = []) throws {
        guard let database, let index = meetings.firstIndex(where: { $0.id == meeting.id }),
              meetings[index] == meeting else { throw WorkspaceFailure.conflict }
        if projectID != meeting.folderID && (pendingEdits.contains(meeting.id) || unsavedNotes[meeting.id] != nil) {
            throw WorkspaceFailure.conflict
        }
        guard add.union(remove).allSatisfy({ !pendingEdits.contains($0) && unsavedNotes[$0] == nil })
        else { throw WorkspaceFailure.conflict }
        try database.applyOrganization(state, previous: organizerStates[meeting.id], meeting: meeting,
                                       projectID: projectID, add: add, remove: remove)
        if meeting.folderID != projectID { meetings[index].folderID = projectID }
        for noteID in add { noteIndex.links[noteID, default: []].insert(meeting.id) }
        for noteID in remove { noteIndex.links[noteID]?.remove(meeting.id) }
        organizerStates[meeting.id] = state
    }

    enum OrganizerDecision {
        case file(String?), keepProject, link(String), unlink(String), skipNote(String)
        case resolve(OrganizerState.FollowUp, completed: Bool), dismiss
    }

    func reviewOrganization(_ decision: OrganizerDecision, for id: String) async throws {
        guard let current = meetings.first(where: { $0.id == id && $0.isMeetingSource && $0.status == .ready })
        else { throw WorkspaceFailure.missing }
        var state = organizerStates[id] ?? OrganizerState(meetingID: id)
        var project = current.folderID
        var add = Set<String>(), remove = Set<String>()
        var rescan = false
        switch decision {
        case .file(let selected):
            if let selected {
                guard current.folderID == nil, folders.contains(where: { $0.id == selected }) else { throw WorkspaceFailure.conflict }
                rescan = true
            } else {
                guard current.folderID != nil, state.payload.automaticProjectID == current.folderID else {
                    throw WorkspaceFailure.conflict
                }
                remove = Set(state.payload.linkedNotes.filter { noteIndex.links[$0]?.contains(id) == true })
                state.payload.linkedNotes = []
            }
            project = selected
            state.payload.manuallyFiled = true
            state.payload.projects = []
            state.payload.automaticProjectID = nil
            state.payload.suggestedNotes = []
            state.payload.followUps = []
        case .keepProject:
            state.payload.projects = []
            state.payload.automaticProjectID = nil
            state.payload.manuallyFiled = true
        case .link(let noteID):
            guard state.payload.suggestedNotes.contains(noteID) else { throw WorkspaceFailure.conflict }
            state.payload.suggestedNotes.removeAll { $0 == noteID }
            add.insert(noteID)
        case .unlink(let noteID):
            guard state.payload.linkedNotes.contains(noteID) else { throw WorkspaceFailure.conflict }
            state.payload.linkedNotes.removeAll { $0 == noteID }
            remove.insert(noteID)
        case .skipNote(let noteID):
            state.payload.suggestedNotes.removeAll { $0 == noteID }
        case .resolve(let evidence, let completed):
            guard state.payload.followUps.contains(evidence) else { throw WorkspaceFailure.conflict }
            let previous = state
            state.payload.followUps.removeAll { $0.id == evidence.id }
            if completed {
                guard evidence.possibleDelivery, let row = taskCatalog[evidence.id], evidence.matches(row),
                      row.folderID == current.folderID else { throw WorkspaceFailure.conflict }
                var task = row.task
                task.toggle()
                let confirmation = OrganizerConfirmation(previous: previous, resolved: state, evidence: evidence)
                try saveTask(task, replacing: row, confirmation: confirmation)
                organizerStates[id] = state
                return
            }
        case .dismiss:
            state.payload.projects = []
            state.payload.automaticProjectID = nil
            state.payload.linkedNotes = []
            state.payload.suggestedNotes = []
            state.payload.followUps = []
        }
        try commitOrganization(state, meeting: current, projectID: project, add: add, remove: remove)
        if rescan { try await organizeMeeting(id, mode: .review, requested: true) }
    }
}
