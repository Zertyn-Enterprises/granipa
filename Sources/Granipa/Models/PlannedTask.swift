import Foundation
import GRDB

/// A local calendar day. A trip across time zones must not move a deadline.
struct TaskDay: Codable, Hashable, Comparable, Sendable {
    private let value: Int

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    init(_ date: Date) {
        let c = Self.calendar.dateComponents([.year, .month, .day], from: date)
        value = (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    var date: Date {
        Self.calendar.date(from: DateComponents(year: value / 10000, month: value / 100 % 100, day: value % 100)) ?? .now
    }

    var iso: String { String(format: "%04d-%02d-%02d", value / 10000, value / 100 % 100, value % 100) }

    init?(iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard iso.utf8.count == 10, parts.count == 3, (1...9999).contains(parts[0]),
              (1...12).contains(parts[1]), (1...31).contains(parts[2]),
              let date = Self.calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return nil }
        self.init(date)
        guard self.iso == iso else { return nil }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }
}

/// The answer of the notes program about the day of a task. Without a day, none
/// was clear.
struct ProposedDue: Codable, Hashable, Sendable {
    var day: TaskDay?
}

/// Meeting tasks retain the existing flat ActionItem keys. Only local storage
/// decodes the extra fields. The REST, webhook and LLM types stay unchanged.
struct PlannedTask: Codable, Hashable, Sendable {
    var text: String
    var owner: String?
    var done: Bool?
    var important: Bool?
    var inMyDay: Bool?
    var due: TaskDay?
    /// Only a suggestion. Nil in tasks the notes program was not asked about.
    var proposedDue: ProposedDue?
    var followUp: TaskDay?
    var note: String?
    var completedAt: Date?
    var original: ActionItem?
    // Optional keys keep existing meeting and personal task JSON readable.
    var addedAt: Date?
    var reviewedOn: TaskDay?
    var reviewWith: TaskEntry.ID?
    /// Tasks are addressed by position, and new notes would propose a missing
    /// one again, so a deleted task stays in the list and is never shown.
    var deletedAt: Date?

    mutating func recordReview(on day: TaskDay) {
        reviewedOn = day
        if let followUp, followUp <= day { self.followUp = nil }
    }

    static func normalizedTitle(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!。"))
    }

    var nextDay: TaskDay? {
        if let due, let followUp { return min(due, followUp) }
        return due ?? followUp
    }

    var action: ActionItem { ActionItem(text: text, owner: owner, done: done) }

    mutating func toggle() {
        done = done != true
        completedAt = done == true ? .now : nil
        if done == true { inMyDay = nil } else { reviewedOn = TaskDay(.now) }
    }

    static func read(_ json: String?) throws -> [Self] {
        guard let json, !json.isEmpty, json != "[]" else { return [] }
        return try JSONDecoder().decode([Self].self, from: Data(json.utf8))
    }

    static func encode(_ items: [Self]) throws -> String? {
        guard !items.isEmpty else { return nil }
        return String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
    }

    /// Keep existing positions, user edits and completed items during regeneration.
    /// Equal wording from two different assignees can be two distinct promises.
    /// Deleted ones do not come back either, unless the person asks for them.
    static func append(_ proposed: [ActionItem], to tasks: inout [Self], includingDeleted: Bool = false,
                       fromNotes: Bool = false) -> Int {
        func key(_ item: ActionItem) -> ActionItem {
            return ActionItem(text: normalizedTitle(item.text), owner: TaskOwner(item.owner).key)
        }
        let known = includingDeleted ? tasks.filter { $0.deletedAt == nil } : tasks
        var seen = Set(known.map { key($0.action) })
        seen.formUnion(known.compactMap(\.original).map(key))
        let count = tasks.count
        for item in proposed {
            let signature = key(item)
            guard !signature.text.isEmpty, seen.insert(signature).inserted else { continue }
            tasks.append(Self(text: item.text, owner: item.owner, done: item.done,
                              proposedDue: fromNotes ? ProposedDue(day: item.due) : nil))
        }
        return tasks.count - count
    }
}

struct PersonalTask: Codable, Identifiable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    let id: String
    let createdAt: Date
    var content: PlannedTask
    var folderID: String?
}

enum TaskOwner: Equatable, Sendable {
    case mine, unassigned, other(String)

    init(_ owner: String?) {
        guard let owner, !owner.isEmpty else { self = .unassigned; return }
        let name = owner.contains(where: \.isWhitespace)
            ? owner.split(whereSeparator: \.isWhitespace).joined(separator: " ") : owner
        switch name.lowercased() {
        case "you", "me", "myself", "yo", "tú", "tu", "usted", "eu", "você", "vous", "moi",
            "user", "the user", "usuario", "el usuario":
            self = .mine
        case "", "-", "—", "n/a", "tbd", "unknown", "unassigned", "sin asignar", "por asignar", "sin responsable":
            self = .unassigned
        default:
            self = .other(name)
        }
    }

    var name: String {
        switch self {
        case .mine: "You"
        case .unassigned: "Unassigned"
        case .other(let name): name
        }
    }

    var key: String { name.lowercased() }
}

struct TaskEntry: Identifiable, Equatable, Sendable {
    enum ID: Hashable, Codable, Sendable {
        case personal(String)
        case meeting(String, Int)
    }
    let id: ID
    let task: PlannedTask
    let source: String
    /// For the tasks of a meeting, when it took place.
    let createdAt: Date
    let folderID: String?
    var meetingID: String? {
        if case .meeting(let id, _) = id { return id }
        return nil
    }
    let owner: TaskOwner
    let searchText: String

    init(id: ID, task: PlannedTask, source: String, createdAt: Date, folderID: String?) {
        self.id = id
        self.task = task
        self.source = source
        self.createdAt = createdAt
        self.folderID = folderID
        owner = TaskOwner(task.owner)
        searchText = "\(task.text) \(owner.name) \(task.owner ?? "") \(source) \(task.note ?? "")"
    }
}

/// Cache by the actual JSON, so notes autosaves, tab switches and searches do
/// not re-decode the collection. A malformed record is never replaced with [].
struct TaskCatalog {
    private struct List {
        let json: String
        let rows: [TaskEntry]
        let shown: [TaskEntry]
        let open: Int
    }

    private var lists: [String: List] = [:]
    private var personalOffsets: [String: Int] = [:]
    private(set) var unreadable: Set<String> = []
    private(set) var entries: [TaskEntry] = []
    private(set) var openCounts: [String: Int] = [:]
    private(set) var openCount = 0

    func count(for meetingID: String) -> Int { lists[meetingID]?.shown.count ?? 0 }

    /// Everyone else who has a task, by name.
    var people: [String] {
        var names: [String: String] = [:]
        for entry in entries {
            if case .other(let name) = entry.owner { names[name.lowercased()] = name }
        }
        return names.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    subscript(id: TaskEntry.ID) -> TaskEntry? {
        switch id {
        case .meeting(let source, let index):
            guard let rows = lists[source]?.rows, rows.indices.contains(index), rows[index].task.deletedAt == nil else { return nil }
            return rows[index]
        case .personal(let key):
            return personalOffsets[key].map { entries[$0] }
        }
    }

    mutating func update(meetings: [Meeting], personal: [PersonalTask]) {
        var current: [String: List] = [:]
        current.reserveCapacity(lists.count)
        unreadable.removeAll()
        openCounts.removeAll(keepingCapacity: true)
        let previousCount = entries.count
        let personal = personal.filter { $0.content.deletedAt == nil }
        personalOffsets = Dictionary(uniqueKeysWithValues: personal.enumerated().map { ($0.element.id, $0.offset) })
        entries = personal.map {
            TaskEntry(id: .personal($0.id), task: $0.content, source: "Personal",
                      createdAt: $0.createdAt, folderID: $0.folderID)
        }
        entries.reserveCapacity(max(personal.count, previousCount))
        openCount = personal.count { $0.content.done != true }
        for meeting in meetings {
            guard let json = meeting.actionItemsJSON, json != "[]", !json.isEmpty else { continue }
            let list: List
            if let cached = lists[meeting.id], cached.json == json,
                let first = cached.rows.first, first.source == meeting.title,
                first.folderID == meeting.folderID, first.createdAt == meeting.heldAt
            {
                list = cached
            } else if let parsed = try? PlannedTask.read(json) {
                let rows = parsed.enumerated().map { index, item in
                    TaskEntry(id: .meeting(meeting.id, index), task: item,
                              source: meeting.title, createdAt: meeting.heldAt, folderID: meeting.folderID)
                }
                let shown = rows.filter { $0.task.deletedAt == nil }
                list = List(json: json, rows: rows, shown: shown, open: shown.count { $0.task.done != true })
            } else {
                unreadable.insert(meeting.id)
                continue
            }
            current[meeting.id] = list
            openCounts[meeting.id] = list.open
            openCount += list.open
            entries.append(contentsOf: list.shown)
        }
        lists = current
    }
}

struct TaskChange: Sendable {
    let id: TaskEntry.ID
    let old: PlannedTask
    let new: PlannedTask
}

/// The last change to several tasks, kept until the next one or a restart.
struct TaskUndo {
    let message: String
    let changes: [TaskChange]
}

enum TaskEditError: LocalizedError {
    case changed, empty
    var errorDescription: String? {
        switch self {
        case .changed: "This task or its source changed. Reopen it to see the latest version."
        case .empty: "Enter a task title."
        }
    }
}

extension Meeting {
    mutating func mergeProposedTasks(_ proposed: [ActionItem]) throws {
        guard !proposed.isEmpty else { return }
        var tasks = try PlannedTask.read(actionItemsJSON)
        if PlannedTask.append(proposed, to: &tasks, fromNotes: true) > 0 {
            actionItemsJSON = try PlannedTask.encode(tasks)
        }
    }
}
