import Foundation

enum WorkspaceAccess: String, CaseIterable {
    case off = "Off"
    case readOnly = "Read only"
    case readWrite = "Read & write"
}

/// One catalog drives HTTP routing, MCP discovery and argument validation.
struct WorkspaceTool: Sendable {
    let name: String
    let method: String
    let path: String
    let summary: String
    let required: [String]
    let optional: [String]
    var writes: Bool { method != "GET" }

    init(_ name: String, _ method: String, _ path: String, _ summary: String,
         _ required: [String] = [], _ optional: [String] = []) {
        self.name = name
        self.method = method
        self.path = "/v1/" + path
        self.summary = summary
        self.required = required
        self.optional = optional
    }

    private static let page = ["limit", "offset"]
    private static let filters = page + ["query", "projectID"]
    private static let edits = ["id", "revision"]
    private static let note = ["markdown", "tags", "projectID", "meetingIDs", "pinned", "archived"]
    private static let task = ["owner", "important", "inMyDay", "due", "followUp", "done", "projectID"]
    static let all: [Self] = [
        .init("list_notes", "GET", "notes", "Find notes by title or body. Defaults to active notes. Sorts pinned first.", [],
              filters + ["tag", "meetingID", "pinned", "archived"]),
        .init("get_note", "GET", "notes/{id}", "Read Markdown, project, links and revision. A meeting ID also opens its own notes.", ["id"]),
        .init("create_note", "POST", "notes", "Create a Markdown note, optionally linked to several meetings.", ["title"], note),
        .init("update_note", "PATCH", "notes/{id}", "Change specified fields. Arrays and Markdown replace the whole field. A meeting note shares its title and project with its meeting.", edits, note + ["title"]),
        .init("list_note_versions", "GET", "notes/{id}/versions", "List saved title and Markdown versions, newest first.", ["id"], page),
        .init("save_note_version", "POST", "notes/{id}/versions", "Save the current title and Markdown as a version.", edits),
        .init("restore_note_version", "POST", "notes/{id}/restore", "Restore title and Markdown. Keep a version of the text being replaced.", edits + ["versionID"]),
        .init("list_projects", "GET", "projects", "Find projects by name or team.", [], page + ["query"]),
        .init("get_project", "GET", "projects/{id}", "Read a project and counts of active notes, meetings and open tasks.", ["id"]),
        .init("create_project", "POST", "projects", "Create a project in the sidebar.", ["name"], ["team"]),
        .init("update_project", "PATCH", "projects/{id}", "Rename a project or change its team.", edits, ["name", "team"]),
        .init("list_tasks", "GET", "tasks", "List commitments in agenda order. Use review for overdue work, check-ins and possible forgotten commitments. Filter by owner, reason, source or project.", [],
              filters + ["scope", "sourceID", "owner", "important", "reason"]),
        .init("get_task", "GET", "tasks/{id}", "Read a task and its current revision.", ["id"]),
        .init("create_task", "POST", "tasks", "Create a task for You or another owner. A source inherits its project.", ["text"], task + ["sourceID"]),
        .init("update_task", "PATCH", "tasks/{id}", "Plan, assign, complete or reopen. Only personal tasks can change project directly.", edits, task + ["text", "reviewed"]),
        .init("list_meetings", "GET", "workspace/meetings", "Find recorded or scheduled meetings by title or summary, or those needing organizer review.", [], filters + ["needsReview"]),
        .init("get_meeting", "GET", "workspace/meetings/{id}", "Read summary, notes, draft and linked note IDs.", ["id"]),
        .init("list_project_suggestions", "GET", "workspace/project-suggestions", "Read project suggestions from recurring topics in unfiled meetings and notes.", [], page),
        .init("review_meeting", "POST", "workspace/meetings/{id}/review", "Scan for connections or review an existing suggestion using the reviewRevision from get_meeting. For a task, provide taskID and taskRevision. Confirm a delivery only on explicit user instruction.", edits + ["decision", "reviewRevision"], ["taskID", "taskRevision", "noteID"]),
        .init("assign_meeting_project", "PATCH", "workspace/meetings/{id}", "Move a meeting and its own notes and tasks.", edits + ["projectID"]),
        .init("get_transcript", "GET", "workspace/meetings/{id}/transcript", "Read final transcript segments in meeting-relative seconds.", ["id"], page),
        .init("export_meeting", "GET", "workspace/meetings/{id}/export", "Export meeting, tasks and transcript as Markdown.", ["id"]),
        .init("enhance_meeting", "POST", "workspace/meetings/{id}/enhance", "Request generation via the configured AI provider. May send data outside this Mac.", edits),
        .init("search_library", "GET", "search", "Search meetings, notes and transcripts with snippets and timestamps. Set related to add local semantic matches.", ["query"], page + ["related"])
    ]

    var schema: [String: Any] {
        let properties = Dictionary(uniqueKeysWithValues: (required + optional).map { ($0, Self.schema(for: $0)) })
        return ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    private static func schema(for key: String) -> [String: Any] {
        switch key {
        case "limit": return ["type": "integer", "minimum": 1, "maximum": 100, "default": 50]
        case "offset": return ["type": "integer", "minimum": 0]
        case "related", "reviewed", "pinned", "archived", "important", "inMyDay", "done", "needsReview": return ["type": "boolean"]
        case "tags", "meetingIDs": return ["type": "array", "items": ["type": "string"]]
        case "decision": return ["type": "string", "enum": ["scan", "keepProject", "undoProject", "link", "unlink", "skipNote", "keepOpen", "confirmDelivery", "dismiss"]]
        case "reason": return ["type": "string", "enum": ReviewReason.allCases.map(\.rawValue)]
        case "scope": return ["type": "string", "enum": ["open", "mine", "waiting", "day", "unassigned", "completed", "review"]]
        case "revision": return ["type": "string", "description": "Copy from the latest read. Reload on conflict."]
        case "due", "followUp": return ["type": "string", "description": "Local YYYY-MM-DD or empty to clear."]
        case "projectID": return ["type": "string", "description": "Project ID or empty to clear."]
        case "sourceID": return ["type": "string", "description": "Note or meeting ID."]
        case "owner": return ["type": "string", "description": "You, a person's name, or empty to unassign."]
        default: return ["type": "string"]
        }
    }

    func validated(_ input: [String: Any], query: Bool) throws -> WorkspaceArguments {
        var fields = input
        for key in required {
            guard let value = fields[key] as? String, key == "projectID" || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw WorkspaceFailure.invalid("Missing \(key).") }
        }
        for (key, value) in input {
            guard required.contains(key) || optional.contains(key) else { throw WorkspaceFailure.invalid("Unknown field.") }
            let spec = Self.schema(for: key)
            let invalid = WorkspaceFailure.invalid("Invalid \(key).")
            switch spec["type"] as? String {
            case "boolean":
                if query {
                    guard let text = value as? String, let boolean = Bool(text) else { throw invalid }
                    fields[key] = boolean
                } else {
                    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw invalid }
                }
            case "integer":
                if query, let text = value as? String { fields[key] = Int(text) }
                guard let number = fields[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let n = number as? Int, n >= (spec["minimum"] as? Int ?? 0),
                      n <= (spec["maximum"] as? Int ?? Int.max) else { throw invalid }
            case "array":
                guard let array = value as? [String], array.count <= 256, array.allSatisfy({ $0.utf8.count <= 256 })
                else { throw invalid }
            default:
                guard let text = value as? String, key == "markdown" || text.utf8.count <= 8192 else { throw invalid }
                if let options = spec["enum"] as? [String], !options.contains(text) { throw invalid }
                if ["title", "text", "name"].contains(key), text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw invalid }
            }
        }
        return WorkspaceArguments(fields: fields)
    }
}

struct WorkspaceArguments {
    let fields: [String: Any]
    subscript(_ key: String) -> String? { fields[key] as? String }
    func flag(_ key: String) -> Bool? { fields[key] as? Bool }
    func strings(_ key: String) -> [String]? { fields[key] as? [String] }
    var id: String { self["id"] ?? "" }
    var offset: Int { fields["offset"] as? Int ?? 0 }
    var limit: Int { fields["limit"] as? Int ?? 50 }

    func page<T>(_ all: [T], transform: (T) -> [String: Any]) -> [String: Any] {
        let items = all.dropFirst(offset).prefix(limit).map(transform)
        return ["items": items, "total": all.count, "offset": offset, "limit": limit]
    }

    func matches(_ text: @autoclosure () -> String) -> Bool {
        guard let q = self["query"], !q.isEmpty else { return true }
        return text().localizedStandardContains(q)
    }

    func day(_ key: String, current: TaskDay?) throws -> TaskDay? {
        guard let value = self[key] else { return current }
        if value.isEmpty { return nil }
        guard let day = TaskDay(iso: value) else { throw WorkspaceFailure.invalid("Invalid \(key). Use YYYY-MM-DD.") }
        return day
    }
}
