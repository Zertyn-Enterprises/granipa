import Foundation

@MainActor
final class WorkspaceAPI {
    private weak var app: AppState?
    let access: WorkspaceAccess
    var tools: [WorkspaceTool] { WorkspaceTool.all.filter { !$0.writes || access == .readWrite } }

    init(app: AppState, access: WorkspaceAccess) {
        self.app = app
        self.access = access
    }

    func revoke() { app = nil }

    func respond(_ request: HTTPRequest) async -> HTTPResponse {
        guard app != nil, access != .off else { return .error(404, "Workspace disabled.") }
        if request.path == "/mcp" { return await mcp(request) }
        if request.path == "/v1/workspace", request.method == "GET" {
            return .object(200, ["access": access.rawValue, "tools": tools.map {
                ["name": $0.name, "method": $0.method, "path": $0.path, "description": $0.summary, "inputSchema": $0.schema]
            }])
        }

        let parts = request.path.components(separatedBy: "/")
        var matched = false
        for tool in WorkspaceTool.all {
            let path = tool.path.components(separatedBy: "/")
            guard path.count == parts.count, zip(path, parts).allSatisfy({ $0 == $1 || ($0 == "{id}" && !$1.isEmpty) }) else { continue }
            matched = true
            guard request.method == tool.method else { continue }
            var fields: [String: Any] = request.query
            if tool.writes {
                guard request.query.isEmpty else { return .error(400, "Use a JSON body for writes.") }
                guard request.hasJSONContent else { return .error(415, "Expected application/json.") }
                guard let body = request.jsonObject else { return .error(400, "Expected a JSON object.") }
                fields = body
            }
            if let index = path.firstIndex(of: "{id}") {
                guard fields["id"] == nil else { return .error(400, "Supply the ID in the path only.") }
                fields["id"] = parts[index]
            }
            return await call(tool, fields: fields, query: !tool.writes)
        }
        return .error(matched ? 405 : 404, matched ? "Method not allowed." : "Unknown route.")
    }

    func call(_ tool: WorkspaceTool, fields: [String: Any], query: Bool = false) async -> HTTPResponse {
        guard let app, let db = app.database, access != .off else { return .error(404, "Workspace disabled.") }
        guard !tool.writes || access == .readWrite else { return .error(403, "Read-only access.") }
        do {
            let args = try tool.validated(fields, query: query)
            if let project = args["projectID"], !project.isEmpty, !app.folders.contains(where: { $0.id == project }) {
                throw WorkspaceFailure.invalid("Unknown project.")
            }
            if tool.writes && !args.id.isEmpty && (app.pendingEdits.contains(args.id) || app.unsavedNotes[args.id] != nil) {
                throw WorkspaceFailure.conflict
            }
            switch tool.name {
            case "search_library":
                let query = args["query"] ?? ""
                var hits = try await db.searchMeetingHits(query: query)
                if args.flag("related") == true {
                    let matched = try await RelatedSearch.shared.find(query, in: app.meetings, excluding: Set(hits.map { $0.meeting.id }))
                    hits += matched ?? []
                }
                return .object(200, args.page(hits) { hit in
                    var item: [String: Any] = ["id": hit.meeting.id, "title": hit.meeting.title,
                                              "isMeeting": hit.meeting.isMeetingSource]
                    item["snippet"] = hit.matchedSnippet
                    if hit.related { item["related"] = true }
                    item["speaker"] = hit.matchedSpeaker
                    item["startSeconds"] = hit.matchedStartSeconds
                    return item
                })
            case "list_notes", "get_note", "create_note", "update_note", "list_note_versions", "save_note_version", "restore_note_version":
                return try notes(tool.name, args, app, db)
            case "list_project_suggestions":
                let snapshot = app.organizerSnapshot
                let suggestions = await TaskSupport.runDetached { snapshot.projectSuggestions() }
                return .object(200, args.page(suggestions) { ["name": $0.name, "reason": $0.reason, "sourceIDs": $0.sources.map(\.id)] })
            case "list_projects", "get_project", "create_project", "update_project":
                return try projects(tool.name, args, app)
            case "list_tasks", "get_task", "create_task", "update_task":
                if tool.name == "list_tasks" || tool.name == "get_task" {
                    await app.checkTaskHistory()
                    guard self.app === app else { return .error(404, "Workspace disabled.") }
                }
                return try tasks(tool.name, args, app)
            default:
                return try await meetings(tool.name, args, app, db)
            }
        } catch let failure as WorkspaceFailure {
            let code = switch failure {
            case .conflict: 409
            case .missing: 404
            case .invalid: 400
            case .unavailable: 503
            }
            return .error(code, failure.localizedDescription)
        } catch let error as TaskEditError {
            return .error(409, error.localizedDescription)
        } catch {
            return .error(500, "Workspace operation failed.")
        }
    }

    private func notes(_ name: String, _ a: WorkspaceArguments, _ app: AppState, _ db: AppDatabase) throws -> HTTPResponse {
        func describe(_ note: WorkspaceNote, source: Bool, detail: Bool) -> [String: Any] {
            var item: [String: Any] = [
                "id": note.id, "title": note.title, "updatedAt": note.info.updatedAt.ISO8601Format(),
                "tags": note.info.tags, "archived": note.info.archived, "pinned": note.info.pinned,
                "meetingIDs": note.meetingIDs.sorted(), "revision": note.revision
            ]
            if detail { item["markdown"] = note.markdown }
            if source { item["sourceMeetingID"] = note.id }
            item["projectID"] = note.projectID
            return item
        }
        if name == "list_notes" {
            let index = app.noteIndex
            let filters = NoteFilters(scope: a.flag("archived") == true ? .archive : .all,
                                      projectID: a["projectID"], tag: a["tag"], query: a["query"] ?? "")
            let rows = filters.filtered(app.meetings, index: index, linkedTo: a["meetingID"], pinned: a.flag("pinned"))
            return .object(200, a.page(rows) { describe(index.document($0), source: $0.isMeetingSource, detail: false) })
        }
        let current = app.meetings.first { $0.id == a.id }
        let prior = current.map(app.noteIndex.document)
        if name != "create_note", prior == nil { throw WorkspaceFailure.missing }
        let source = current?.isMeetingSource == true
        var doc = prior ?? WorkspaceNote(title: "", markdown: "", info: NoteInfo(id: UUID().uuidString, updatedAt: .now), meetingIDs: [])
        if name == "get_note" { return .object(200, describe(doc, source: source, detail: true)) }
        if name == "list_note_versions" {
            let page = try db.noteVersions(doc.id, limit: a.limit, offset: a.offset)
            let items = page.rows.map { version in
                ["id": version.id, "title": version.title, "markdown": version.markdown, "savedAt": version.savedAt.ISO8601Format()]
            }
            return .object(200, ["items": items, "total": page.total, "offset": a.offset, "limit": a.limit])
        }
        guard prior?.revision == a["revision"] else { throw WorkspaceFailure.conflict }
        if name == "save_note_version" {
            try db.checkpoint(doc)
        } else {
            if name == "restore_note_version" {
                guard let version = try db.noteVersion(doc.id, versionID: a["versionID"] ?? "") else { throw WorkspaceFailure.missing }
                doc.title = version.title
                doc.markdown = version.markdown
            } else {
                doc.title = a["title"] ?? doc.title
                doc.markdown = a["markdown"] ?? doc.markdown
                doc.info.tags = a.strings("tags") ?? doc.info.tags
                doc.info.pinned = a.flag("pinned") ?? doc.info.pinned
                doc.info.archived = a.flag("archived") ?? doc.info.archived
                if let ids = a.strings("meetingIDs") { doc.meetingIDs = Set(ids) }
                if let id = a["projectID"] { doc.projectID = id.isEmpty ? nil : id }
            }
            doc = try app.storeNote(doc, previous: prior, checkpoint: true)
        }
        return .object(prior == nil ? 201 : 200, describe(doc, source: source, detail: true))
    }

    private func projects(_ name: String, _ a: WorkspaceArguments, _ app: AppState) throws -> HTTPResponse {
        func revision(_ f: Folder) -> String { WorkspaceRevision.digest([f.id, f.name, f.team ?? ""]) }
        func describe(_ f: Folder) -> [String: Any] {
            var item: [String: Any] = ["id": f.id, "name": f.name, "revision": revision(f)]
            item["team"] = f.team
            return item
        }
        if name == "list_projects" {
            return .object(200, a.page(app.folders.filter { a.matches($0.name + " " + ($0.team ?? "")) }, transform: describe))
        }
        let prior = app.folders.first { $0.id == a.id }
        if name != "create_project", prior == nil { throw WorkspaceFailure.missing }
        if name == "get_project", let prior {
            var result = describe(prior)
            let counts = app.projectCounts(a.id)
            result["activeNotes"] = counts.notes
            result["meetings"] = counts.meetings
            result["openTasks"] = counts.open
            result["mine"] = counts.mine
            result["waiting"] = counts.waiting
            result["unassigned"] = counts.open - counts.mine - counts.waiting
            return .object(200, result)
        }
        guard prior.map(revision) == a["revision"] else { throw WorkspaceFailure.conflict }
        var folder = Folder.new(name: a["name"] ?? prior?.name ?? "", team: a["team"] ?? prior?.team)
        if let prior { folder.id = prior.id; folder.position = prior.position }
        try app.saveProject(folder)
        return .object(prior == nil ? 201 : 200, describe(folder))
    }

    private func tasks(_ name: String, _ a: WorkspaceArguments, _ app: AppState) throws -> HTTPResponse {
        let entries = app.taskCatalog.entries
        let today = TaskDay(.now)
        let review = app.taskReview(today: today)
        if name == "list_tasks" {
            let scope: TaskScope = switch a["scope"] {
            case "review": .review
            case "day": .day
            case "waiting": .waiting
            case "mine": .mine
            case "unassigned": .unassigned
            case "completed": .completed
            default: .open
            }
            let filtered = entries.filter { row in
                if let reason = a["reason"], review.items[row.id]?.reason?.rawValue != reason { return false }
                if let owner = a["owner"], row.owner.key != TaskOwner(owner).key { return false }
                if let id = a["sourceID"], row.meetingID != id { return false }
                if let project = a["projectID"], project != row.folderID ?? "" { return false }
                if let important = a.flag("important"), (row.task.important ?? false) != important { return false }
                // TaskEntry.searchText also includes the private local comment.
                return a.matches(row.task.text + " " + row.owner.name + " " + row.source)
            }
            let rows = TaskFilters(scope: scope).results(in: filtered, today: today, review: review).sections.flatMap(\.rows)
            return .object(200, a.page(rows) { $0.publicTask(review) })
        }
        let prior = entries.first { $0.publicID == a.id }
        if name != "create_task", prior == nil { throw WorkspaceFailure.missing }
        if name == "get_task", let prior { return .object(200, prior.publicTask(review)) }
        guard prior?.publicRevision == a["revision"] else { throw WorkspaceFailure.conflict }
        let source = prior?.meetingID ?? a["sourceID"]
        if let source {
            guard app.meetings.contains(where: { $0.id == source }) else { throw WorkspaceFailure.missing }
            guard a["projectID"] == nil else { throw WorkspaceFailure.invalid("The task inherits its source project.") }
            guard !app.pendingEdits.contains(source) else { throw WorkspaceFailure.conflict }
        }
        var task = prior?.task ?? PlannedTask(text: "", owner: "You")
        task.text = a["text"] ?? task.text
        if let owner = a["owner"] { task.owner = owner.isEmpty ? nil : owner }
        task.important = a.flag("important") ?? task.important
        task.inMyDay = a.flag("inMyDay") ?? task.inMyDay
        if a.flag("reviewed") == true { task.recordReview(on: today) }
        task.due = try a.day("due", current: task.due)
        task.followUp = try a.day("followUp", current: task.followUp)
        if let done = a.flag("done"), done != (task.done ?? false) { task.toggle() }
        if task.done == true { task.inMyDay = nil }
        let id = try app.saveTask(task, replacing: prior, meetingID: source, projectID: a["projectID"])
        guard let row = app.taskCatalog[id] else { throw WorkspaceFailure.unavailable }
        return .object(prior == nil ? 201 : 200, row.publicTask(app.taskReview(today: today)))
    }

    private func meetings(_ name: String, _ a: WorkspaceArguments, _ app: AppState, _ db: AppDatabase) async throws -> HTTPResponse {
        func revision(_ m: Meeting) -> String {
            WorkspaceRevision.digest([m.id, m.title, m.folderID ?? "", m.status.rawValue, m.notesMarkdown, m.summary ?? ""])
        }
        let reviews = app.organizerReviews
        func reviewRevision(_ m: Meeting) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(reviews[m.id]?.payload)
            return WorkspaceRevision.digest([revision(m), data.base64EncodedString()])
        }
        func describe(_ m: Meeting) -> [String: Any] {
            var result: [String: Any] = ["id": m.id, "title": m.title, "createdAt": m.createdAt.ISO8601Format(),
                                         "status": m.status.rawValue, "language": m.language, "revision": revision(m)]
            result["projectID"] = m.folderID
            result["needsReview"] = reviews[m.id] != nil
            return result
        }
        if name == "list_meetings" {
            let rows = app.meetings.filter { meeting in
                if let project = a["projectID"], project != meeting.folderID ?? "" { return false }
                if let review = a.flag("needsReview"), review != (reviews[meeting.id] != nil) { return false }
                return meeting.isMeetingSource && a.matches(meeting.title + " " + (meeting.summary ?? ""))
            }
            return .object(200, a.page(rows, transform: describe))
        }
        guard var meeting = app.meetings.first(where: { $0.id == a.id && $0.isMeetingSource }) else { throw WorkspaceFailure.missing }
        switch name {
        case "get_meeting":
            var item = describe(meeting)
            item["reviewRevision"] = try reviewRevision(meeting)
            if let review = reviews[meeting.id]?.payload {
                var organization: [String: Any] = [
                    "projectMatches": review.projects.map { ["projectID": $0.id, "reasons": $0.reasons] as [String: Any] },
                    "linkedNoteIDs": review.linkedNotes, "suggestedNoteIDs": review.suggestedNotes
                ]
                organization["automaticProjectID"] = review.automaticProjectID
                organization["followUps"] = review.followUps.compactMap { match -> [String: Any]? in
                    guard let row = app.taskCatalog[match.id], match.matches(row) else { return nil }
                    var result: [String: Any] = ["taskID": row.publicID, "taskRevision": row.publicRevision, "evidence": match.evidence,
                        "possibleDelivery": match.possibleDelivery, "generated": match.generated]
                    result["seconds"] = match.seconds
                    return result
                }
                item["organizer"] = organization
            }
            item["summary"] = meeting.summary
            item["markdown"] = meeting.notesMarkdown
            item["enhancedNotesMarkdown"] = meeting.enhancedNotesMarkdown
            item["emailDraft"] = meeting.emailDraft
            item["linkedNoteIDs"] = app.noteIndex.links.compactMap { $0.value.contains(a.id) ? $0.key : nil }.sorted()
            return .object(200, item)
        case "review_meeting":
            guard meeting.status == .ready, !app.organizing.contains(a.id),
                  a["revision"] == revision(meeting), try a["reviewRevision"] == reviewRevision(meeting)
            else { throw WorkspaceFailure.conflict }
            if a["decision"] == "scan" {
                try await app.organizeMeeting(a.id, mode: .review, requested: true)
            } else {
                guard let review = reviews[a.id]?.payload else { throw WorkspaceFailure.conflict }
                let decision: AppState.OrganizerDecision
                switch a["decision"] {
                case "keepProject" where review.automaticProjectID != nil: decision = .keepProject
                case "undoProject" where review.automaticProjectID != nil: decision = .file(nil)
                case "link", "skipNote", "unlink":
                    guard let note = a["noteID"] else { throw WorkspaceFailure.invalid("Supply noteID.") }
                    switch a["decision"] {
                    case "unlink" where review.linkedNotes.contains(note): decision = .unlink(note)
                    case "link" where review.suggestedNotes.contains(note): decision = .link(note)
                    case "skipNote" where review.suggestedNotes.contains(note): decision = .skipNote(note)
                    default: throw WorkspaceFailure.conflict
                    }
                case "keepOpen", "confirmDelivery":
                    guard let match = review.followUps.first(where: { app.taskCatalog[$0.id]?.publicID == a["taskID"] }),
                          let row = app.taskCatalog[match.id], row.publicRevision == a["taskRevision"],
                          row.meetingID.map({ !app.pendingEdits.contains($0) && app.unsavedNotes[$0] == nil }) ?? true
                    else { throw WorkspaceFailure.conflict }
                    decision = .resolve(match, completed: a["decision"] == "confirmDelivery")
                case "dismiss": decision = .dismiss
                default: throw WorkspaceFailure.conflict
                }
                try await app.reviewOrganization(decision, for: a.id)
            }
            return .object(200, ["id": a.id, "needsReview": app.organizerReviews[a.id] != nil])
        case "assign_meeting_project":
            guard a["revision"] == revision(meeting) else { throw WorkspaceFailure.conflict }
            meeting.folderID = a["projectID"] == "" ? nil : a["projectID"]
            try app.persist(meeting, in: db)
            return .object(200, describe(meeting))
        case "enhance_meeting":
            guard a["revision"] == revision(meeting) else { throw WorkspaceFailure.conflict }
            Task { [weak self] in await self?.app?.enhance(meetingID: meeting.id) }
            return .object(202, ["id": meeting.id, "status": "requested"])
        case "get_transcript", "export_meeting":
            let folder = app.folder(for: meeting)
            let (limit, offset) = (a.limit, a.offset)
            return try await Task.detached(priority: .utility) { [meeting] in
                if name == "export_meeting" {
                    let segments = try db.fetchSegments(meetingID: meeting.id, finalOnly: true, includeWords: false)
                    return .json(200, ["markdown": MeetingExporter.markdown(meeting: meeting, segments: segments, folder: folder)])
                }
                let page = try db.transcriptPage(meetingID: meeting.id, limit: limit, offset: offset)
                return HTTPResponse.object(200, ["total": page.total, "offset": offset, "limit": limit,
                    "items": page.rows.map { segment -> [String: Any] in
                        ["speaker": segment.speaker, "text": segment.text, "channel": segment.channel.rawValue,
                         "startSeconds": segment.startSeconds, "endSeconds": segment.endSeconds]
                    }])
            }.value
        default: throw WorkspaceFailure.missing
        }
    }
}

private extension TaskEntry {
    var publicID: String { Self.publicID(id) }
    static func publicID(_ id: ID) -> String {
        switch id {
        case .personal(let uuid): "p.\(uuid)"
        case .meeting(let uuid, let index): "m.\(uuid).\(index)"
        }
    }

    var publicRevision: String {
        var fields = [publicID, task.text, task.owner ?? "", folderID ?? "",
                                  task.due?.iso ?? "", task.followUp?.iso ?? "",
                                  String(task.important == true), String(task.inMyDay == true), String(task.done == true)]
        if let day = task.reviewedOn { fields += ["reviewed", day.iso] }
        if let original = task.reviewWith { fields += ["reviewWith", Self.publicID(original)] }
        return WorkspaceRevision.digest(fields)
    }

    func publicTask(_ review: TaskReview) -> [String: Any] {
        var item: [String: Any] = [
            "id": publicID, "text": task.text, "owner": owner.name, "done": task.done == true,
            "important": task.important == true, "inMyDay": task.inMyDay == true,
            "source": source, "revision": publicRevision, "createdAt": createdAt.ISO8601Format()
        ]
        item["sourceID"] = meetingID
        item["projectID"] = folderID
        item["due"] = task.due?.iso
        item["followUp"] = task.followUp?.iso
        item["completedAt"] = task.completedAt?.ISO8601Format()
        item["reviewedOn"] = task.reviewedOn?.iso
        if let info = review.items[id] {
            item["reason"] = info.reason?.rawValue
            item["daysWithoutUpdate"] = info.idleDays
            item["possibleDuplicateID"] = info.duplicate.map(Self.publicID)
            item["reviewWithID"] = info.groupedWith.map(Self.publicID)
            if !info.repeats.isEmpty { item["repeatIDs"] = info.repeats.map(Self.publicID) }
            item["suggestedDue"] = info.hint?.day.iso
            item["datePhrase"] = info.hint?.phrase
            item["lastMentionID"] = info.mention?.meetingID
            item["lastMentionAt"] = info.mention?.date.ISO8601Format()
            item["lastMentionSeconds"] = info.mention?.evidence.seconds
        }
        return item
    }
}
