import Foundation

/// Snapshot only public task fields. A generated outline can be exported.
struct ProjectBrief {
    let name: String
    let sources: [Meeting]
    let tasks: [TaskEntry]

    @MainActor init(_ id: String, app: AppState) {
        name = app.folders.first { $0.id == id }?.name ?? "Project"
        sources = app.meetings.filter {
            $0.folderID == id && $0.status == .ready && ($0.isMeetingSource || app.noteIndex.info[$0.id]?.archived != true)
        }.sorted { $0.createdAt > $1.createdAt }
        tasks = TaskFilters(scope: .open, grouping: .date, folderID: id)
            .results(in: app.taskCatalog.entries, today: TaskDay(.now)).sections.flatMap(\.rows)
    }

    /// Show only explicit decision sections, never infer a decision from a task.
    static func decisions(in item: Meeting) -> [String] {
        var lines: [String] = []
        for body in [item.notesMarkdown, item.enhancedNotesMarkdown ?? ""] where !body.isEmpty {
            var inSection = false
            for block in MarkdownParser.parse(body) {
                switch block {
                case let .heading(_, title):
                    let heading = MeetingOrganizer.normalized(title)
                    inSection = ["decision", "decisions", "key decisions", "decisiones", "decisiones clave", "acuerdos"].contains(heading)
                case let .bullet(_, text), let .numbered(_, _, text), let .paragraph(text):
                    if inSection && !lines.contains(text) { lines.append(text) }
                }
            }
        }
        return lines
    }

    var outline: String {
        var sections = ["## " + name + " · " + TaskDay(.now).iso]
        func section(_ title: String, entries: [TaskEntry]) {
            guard !entries.isEmpty else { return }
            let lines = entries.map { row in
                let date = row.task.due.map { " · Due " + $0.iso } ?? ""
                let check = row.task.followUp.map { " · Follow up " + $0.iso } ?? ""
                return "- " + row.owner.name + " · " + row.task.text + date + check
            }
            sections.append("## " + title + "\n" + lines.joined(separator: "\n"))
        }
        section("My tasks", entries: tasks.filter { $0.owner == .mine })
        section("Waiting on", entries: tasks.filter { if case .other = $0.owner { true } else { false } })
        section("Unassigned", entries: tasks.filter { $0.owner == .unassigned })
        let decisions = sources.filter(\.isMeetingSource).prefix(5).flatMap { item in
            Self.decisions(in: item).map { "- " + $0 + " · " + item.title }
        }
        if !decisions.isEmpty { sections.append("## Decisions\n" + decisions.joined(separator: "\n")) }
        sections.append("## Next steps\n")
        return sections.joined(separator: "\n\n")
    }
}

extension WorkspaceNote {
    static func link(to item: Meeting) -> String {
        let label = item.title.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return "[\(label)](granipa-note://open/\(item.id))"
    }

    static func linkedID(_ url: URL) -> String? {
        guard url.scheme == "granipa-note", url.host == "open", url.pathComponents.count == 2,
              UUID(uuidString: url.lastPathComponent) != nil else { return nil }
        return url.lastPathComponent
    }

    static func links(to id: String, in text: String) -> Bool {
        text.contains("](granipa-note://open/" + id + ")")
    }
}
