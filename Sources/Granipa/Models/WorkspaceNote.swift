import CryptoKit
import Foundation
import GRDB

/// The note body has one owner: the existing meeting or quick-note record.
/// Only extra organization data goes into the workspace tables.
struct NoteInfo: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    let id: String
    var pinned = false
    var archived = false
    var tags: [String] = []
    var updatedAt: Date
}

struct NoteLink: Codable, FetchableRecord, PersistableRecord, Sendable {
    let noteID: String
    let meetingID: String
}

struct NoteVersion: Codable, Identifiable, FetchableRecord, PersistableRecord, Sendable {
    var id = UUID().uuidString
    let noteID: String
    let title: String
    let markdown: String
    var savedAt = Date.now
}

struct NoteIndex: Sendable {
    var info: [String: NoteInfo] = [:]
    var links: [String: Set<String>] = [:]

    func document(_ item: Meeting) -> WorkspaceNote {
        WorkspaceNote(
            title: item.title, markdown: item.notesMarkdown, projectID: item.folderID,
            info: info[item.id] ?? NoteInfo(id: item.id, updatedAt: item.createdAt),
            meetingIDs: links[item.id, default: []])
    }

    func contains(_ meeting: Meeting) -> Bool {
        info[meeting.id] != nil || MeetingLibrary.isNote(meeting)
    }

    mutating func remove(_ id: String) {
        info[id] = nil
        links[id] = nil
        for key in links.keys where links[key]?.contains(id) == true {
            links[key]?.remove(id)
        }
    }
}

struct NoteFilters: Equatable {
    enum Scope: String, CaseIterable {
        case all = "All notes"
        case pinned = "Pinned"
        case meetings = "With meetings"
        case archive = "Archive"
    }

    var scope: Scope = .all
    var projectID: String?
    var tag: String?
    var query = ""
    var alphabetical = false

    func filtered(_ meetings: [Meeting], index: NoteIndex, linkedTo: String? = nil, pinned: Bool? = nil) -> [Meeting] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return meetings.filter { meeting in
            if let projectID, (meeting.folderID ?? "") != projectID { return false }
            if let linkedTo, meeting.id != linkedTo, index.links[meeting.id]?.contains(linkedTo) != true { return false }
            let info = index.info[meeting.id]
            guard index.contains(meeting), (info?.archived == true) == (scope == .archive) else { return false }
            if let pinned, (info?.pinned ?? false) != pinned { return false }
            if scope == .pinned && info?.pinned != true { return false }
            if scope == .meetings && !meeting.isMeetingSource && index.links[meeting.id, default: []].isEmpty {
                return false
            }
            if let tag, info?.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) != true { return false }
            return terms.allSatisfy { term in
                meeting.title.localizedStandardContains(term) || meeting.notesMarkdown.localizedStandardContains(term)
                    || info?.tags.contains(where: { $0.localizedStandardContains(term) }) == true
            }
        }.sorted { a, b in
            let left = index.info[a.id], right = index.info[b.id]
            if (left?.pinned == true) != (right?.pinned == true) { return left?.pinned == true }
            if alphabetical { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
            return (left?.updatedAt ?? a.createdAt) > (right?.updatedAt ?? b.createdAt)
        }
    }
}

struct WorkspaceNote: Identifiable, Equatable, Sendable {
    var title: String
    var markdown: String
    var projectID: String?
    var info: NoteInfo
    var meetingIDs: Set<String>
    var id: String { info.id }
    var revision: String {
        WorkspaceRevision.digest([id, title, markdown, projectID ?? "", info.pinned.description,
                                  info.archived.description, "tags", String(info.tags.count)]
                                 + info.tags + meetingIDs.sorted())
    }

    static func normalizedTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        return tags.map {
            $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#")))
        }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

enum WorkspaceRevision {
    static func digest(_ fields: [String]) -> String {
        // Length prefixes distinguish e.g. two tags from one tag containing a separator.
        var hash = SHA256()
        for field in fields {
            hash.update(data: Data("\(field.utf8.count):".utf8))
            hash.update(data: Data(field.utf8))
        }
        return Data(hash.finalize()).base64EncodedString()
    }
}

enum WorkspaceFailure: LocalizedError {
    case unavailable, missing, conflict, invalid(String)
    var errorDescription: String? {
        switch self {
        case .unavailable: "The workspace is unavailable."
        case .missing: "The requested item no longer exists."
        case .conflict: "The item changed or has unsaved edits. Reload it before saving."
        case .invalid(let message): message
        }
    }
}

extension Meeting {
    var isMeetingSource: Bool {
        hasAudio || startedAt != nil || endedAt != nil || calendarEventID != nil || status == .recording
    }
}

extension AppDatabase {
    func fetchNoteIndex() throws -> NoteIndex {
        try writer.read { db in
            var index = NoteIndex()
            for item in try NoteInfo.fetchAll(db) { index.info[item.id] = item }
            for link in try NoteLink.fetchAll(db) { index.links[link.noteID, default: []].insert(link.meetingID) }
            return index
        }
    }

    func noteVersions(_ id: String, limit: Int? = nil, offset: Int = 0) throws -> (total: Int, rows: [NoteVersion]) {
        try writer.read { db in
            let versions = NoteVersion.filter(Column("noteID") == id).order(Column("savedAt").desc, Column("id"))
            if let limit {
                return try (versions.fetchCount(db), versions.limit(limit, offset: offset).fetchAll(db))
            }
            let rows = try versions.fetchAll(db)
            return (rows.count, rows)
        }
    }

    func noteVersion(_ id: String, versionID: String) throws -> NoteVersion? {
        try writer.read { db in
            try NoteVersion.filter(Column("noteID") == id && Column("id") == versionID).fetchOne(db)
        }
    }

    func checkpoint(_ note: WorkspaceNote) throws {
        try writer.write { db in
            try NoteVersion(noteID: note.id, title: note.title, markdown: note.markdown).insert(db)
        }
    }

    func storeNote(_ note: WorkspaceNote, previous: WorkspaceNote?, language: String, checkpoint: Bool,
                   decisions: [OrganizerState] = []) throws -> Meeting {
        try writer.write { db in
            var meeting: Meeting
            if let previous {
                guard let current = try Meeting.fetchOne(db, key: note.id) else { throw WorkspaceFailure.missing }
                guard current.title == previous.title, current.notesMarkdown == previous.markdown,
                      current.folderID == previous.projectID else { throw WorkspaceFailure.conflict }
                meeting = current
                if checkpoint, previous.markdown != note.markdown || previous.title != note.title {
                    try NoteVersion(noteID: note.id, title: previous.title, markdown: previous.markdown).insert(db)
                }
            } else {
                meeting = Meeting.new(title: note.title, language: language)
                meeting.id = note.id
            }
            meeting.title = note.title
            meeting.notesMarkdown = note.markdown
            meeting.folderID = note.projectID
            if previous != nil {
                try meeting.update(db, columns: ["title", "notesMarkdown", "folderID"])
            } else {
                try meeting.insert(db)
            }
            try note.info.save(db)
            for decision in decisions { try decision.save(db) }
            let old = previous?.meetingIDs ?? []
            for id in old.subtracting(note.meetingIDs) {
                try db.execute(sql: "DELETE FROM noteLink WHERE noteID = ? AND meetingID = ?", arguments: [note.id, id])
            }
            for id in note.meetingIDs.subtracting(old) {
                guard id != note.id, try Meeting.fetchOne(db, key: id)?.isMeetingSource == true
                else { throw WorkspaceFailure.invalid("Choose a recorded or scheduled meeting.") }
                try NoteLink(noteID: note.id, meetingID: id).insert(db)
            }
            return meeting
        }
    }
}

extension AppState {
    var notes: [Meeting] { meetings.filter { noteIndex.contains($0) } }

    func note(_ id: String) -> WorkspaceNote? {
        guard let item = meetings.first(where: { $0.id == id }), noteIndex.contains(item) else { return nil }
        return noteIndex.document(item)
    }

    @discardableResult
    func storeNote(_ input: WorkspaceNote, previous: WorkspaceNote?, checkpoint: Bool = false) throws -> WorkspaceNote {
        guard let database else { throw WorkspaceFailure.unavailable }
        if let previous {
            guard previous.id == input.id, let current = meetings.first(where: { $0.id == input.id }),
                  noteIndex.document(current).revision == previous.revision else { throw WorkspaceFailure.conflict }
        }
        if let id = input.projectID, !folders.contains(where: { $0.id == id }) {
            throw WorkspaceFailure.invalid("The selected project does not exist.")
        }
        var document = input
        document.info.tags = WorkspaceNote.normalizedTags(input.info.tags)
        document.info.updatedAt = .now
        var decisions: [OrganizerState] = []
        if previous?.projectID != document.projectID, let manual = manualOrganization(for: document.id) {
            decisions.append(manual)
        }
        for id in document.meetingIDs.symmetricDifference(previous?.meetingIDs ?? []) {
            guard var state = organizerStates[id],
                  state.payload.linkedNotes.contains(document.id) || state.payload.suggestedNotes.contains(document.id)
            else { continue }
            state.payload.linkedNotes.removeAll { $0 == document.id }
            state.payload.suggestedNotes.removeAll { $0 == document.id }
            decisions.append(state)
        }
        let stored = try database.storeNote(document, previous: previous,
            language: UserDefaults.standard.string(forKey: "defaultLocale") ?? "auto", checkpoint: checkpoint,
            decisions: decisions)
        for decision in decisions { organizerStates[decision.meetingID] = decision }
        noteIndex.info[document.id] = document.info
        noteIndex.links[document.id] = document.meetingIDs
        if let index = meetings.firstIndex(where: { $0.id == stored.id }) {
            meetings[index] = stored
        } else {
            meetings.insert(stored, at: 0)
        }
        return document
    }

    func openNote(_ id: String) {
        reveal(.notes)
        noteFilters = NoteFilters(scope: noteIndex.info[id]?.archived == true ? .archive : .all)
        notesSelection = id
    }

    @discardableResult
    func newNote(projectID: String? = nil, meetingID: String? = nil, copy: WorkspaceNote? = nil,
                 tag: String? = nil) -> Bool {
        let new = WorkspaceNote(
            title: copy.map { "\($0.title) copy" } ?? "Untitled note",
            markdown: copy?.markdown ?? "", projectID: copy?.projectID ?? projectID,
            info: NoteInfo(id: UUID().uuidString, tags: copy?.info.tags ?? [tag].compactMap { $0 }, updatedAt: .now),
            meetingIDs: copy?.meetingIDs ?? Set([meetingID].compactMap { $0 }))
        do {
            try storeNote(new, previous: nil)
            openNote(new.id)
            return true
        } catch {
            loadError = error.localizedDescription
            return false
        }
    }

    func saveProject(_ project: Folder) throws {
        guard let database else { throw WorkspaceFailure.unavailable }
        try database.save(project)
        folders = try database.fetchFolders()
    }
}
