import Foundation
import GRDB

struct ProjectSuggestion: Identifiable, Sendable {
    let name: String
    let sources: [Meeting]
    let reason: String
    var id: String { WorkspaceRevision.digest([name] + sources.map(\.id).sorted()) }
}

extension MeetingOrganizer {
    /// Require a repeated phrase, named topic or calendar series in independent
    /// sources. Titles supply the proposed name. Body text only corroborates it.
    func projectSuggestions() -> [ProjectSuggestion] {
        let eligible = meetings.filter { meeting in
            meeting.folderID == nil && meeting.status == .ready && notes.info[meeting.id]?.archived != true &&
                history[meeting.id]?.payload.manuallyFiled != true && (meeting.isMeetingSource || notes.contains(meeting))
        }
        let owners = Set(tasks.map { $0.owner.key })
        let generic = Set(["strategy","operations","planning","progress","design","marketing","product","content","development",
                           "business","budget","sales","launch","campaign","editorial","management","production","updates",
                           "growth","revenue","website","pricing","customer","clientes","proyectos","contenido","ventas",
                           "reuniones","equipo","comercial","semanal","decisions","action","items","improve","your"])
        var titles: [String: Set<Int>] = [:]
        var labels: [String: String] = [:]
        var body: [Set<String>] = []
        var seriesGroups: [String: [Int]] = [:]
        for (index, item) in eligible.enumerated() {
            if Task.isCancelled { return [] }
            if let series = Self.series(item) { seriesGroups[series, default: []].append(index) }
            let title = String(item.title.prefix(200))
            let tokens = title.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let meaningful = Self.words(title).subtracting(owners)
            var run = [String]()
            for token in tokens {
                let key = Self.normalized(token)
                guard meaningful.contains(key), key.contains(where: \.isLetter) else { run = []; continue }
                run.append(token)
                for size in 1...min(3, run.count) {
                    if size == 1 && (key.count < 5 || generic.contains(key) || token.first?.isUppercase != true) { continue }
                    let name = run.suffix(size).joined(separator: " ")
                    let phrase = Self.normalized(name)
                    titles[phrase, default: []].insert(index)
                    labels[phrase] = name
                }
            }
            body.append(Self.words(String((item.summary ?? item.notesMarkdown).prefix(1800))))
        }
        var groups: [(String, Set<Int>, Int, String)] = []
        for (key, rows) in titles {
            let terms = Set(key.split(separator: " ").map(String.init))
            let single = terms.count == 1
            guard rows.count > 1 || !single else { continue }
            let supporting = rows.filter { terms.isSubset(of: body[$0]) }
            if single && supporting.isEmpty { continue }
            var matches = rows
            if !single {
                for i in eligible.indices where terms.isSubset(of: body[i]) {
                    let source = eligible[i]
                    if Self.contains(key, in: Self.normalized(String((source.summary ?? source.notesMarkdown).prefix(1800)))) {
                        matches.insert(i)
                    }
                }
            }
            guard matches.count >= 2 else { continue }
            let reason = matches == rows ? "Repeated in the titles" : "Shared by titles and notes or summaries"
            groups.append((labels[key] ?? key, matches, terms.count * 2 + supporting.count + matches.count, reason))
        }
        for ids in seriesGroups.values where ids.count > 1 {
            let name = String(eligible[ids[0]].title.prefix(70)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !Self.words(name).isEmpty { groups.append((name, Set(ids), 10 + ids.count, "Same calendar series")) }
        }
        groups.sort { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2 }
        var result: [ProjectSuggestion] = []
        var included: [Set<Int>] = []
        for (name, rows, _, reason) in groups {
            guard !included.contains(where: { rows.intersection($0).count * 4 >= min(rows.count, $0.count) * 3 })
            else { continue }
            included.append(rows)
            result.append(ProjectSuggestion(name: name, sources: rows.sorted().map { eligible[$0] }, reason: reason))
        }
        return result
    }
}

extension AppState {
    /// User-selected unfiled sources move together. Reject a stale proposal
    /// instead of partially creating a project or overwriting another edit.
    func applyProjectSuggestion(_ suggestion: ProjectSuggestion, name: String, selected: Set<String>) throws {
        let sources = suggestion.sources.filter { selected.contains($0.id) }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let database, !sources.isEmpty, !label.isEmpty, selected.count == sources.count,
              sources.allSatisfy({ $0.folderID == nil && meetings.contains($0) && !pendingEdits.contains($0.id)
                  && unsavedNotes[$0.id] == nil && noteIndex.info[$0.id]?.archived != true }) else { throw WorkspaceFailure.conflict }
        let existing = folders.filter { $0.name.localizedCaseInsensitiveCompare(label) == .orderedSame }
        guard existing.count < 2 else { throw WorkspaceFailure.invalid("Choose a distinct project name.") }
        let project = existing.first ?? Folder.new(name: label, team: nil)
        let prior = organizerStates
        let changed = Dictionary(uniqueKeysWithValues: sources.compactMap { source in
            manualOrganization(for: source.id).map { (source.id, $0) }
        })
        try database.writer.write { db in
            if existing.isEmpty { try project.insert(db) }
            else if try Folder.fetchOne(db, key: project.id) != project { throw WorkspaceFailure.conflict }
            for item in sources {
                guard let current = try Meeting.fetchOne(db, key: item.id), current.folderID == nil,
                      current.status == .ready, current.title == item.title, current.notesMarkdown == item.notesMarkdown,
                      current.summary == item.summary, try OrganizerState.fetchOne(db, key: item.id) == prior[item.id],
                      try NoteInfo.fetchOne(db, key: item.id)?.archived != true else { throw WorkspaceFailure.conflict }
                try db.execute(sql: "UPDATE meeting SET folderID = ? WHERE id = ?", arguments: [project.id, item.id])
                try changed[item.id]?.save(db)
            }
        }
        if existing.isEmpty { folders = try database.fetchFolders() }
        for index in meetings.indices where selected.contains(meetings[index].id) { meetings[index].folderID = project.id }
        organizerStates.merge(changed) { _, latest in latest }
    }
}
