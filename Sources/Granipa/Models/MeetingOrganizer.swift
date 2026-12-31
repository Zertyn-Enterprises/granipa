import Foundation
import GRDB

/// Stored separately from the meeting and the public API payload. A missing row
/// denotes an older recording, which can be reviewed but never auto-filed.
struct OrganizerState: Codable, FetchableRecord, PersistableRecord, Equatable, Sendable {
    let meetingID: String
    var payload = Findings()

    struct Findings: Codable, Equatable, Sendable {
        var people: [String] = []
        var scanned = false
        var manuallyFiled = false
        var projects: [ProjectMatch] = []
        var automaticProjectID: String?
        var linkedNotes: [String] = []
        var suggestedNotes: [String] = []
        var followUps: [FollowUp] = []
    }

    struct ProjectMatch: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let reasons: [String]
    }

    struct FollowUp: Codable, Equatable, Sendable, Identifiable {
        let id: TaskEntry.ID
        let signature: String
        let evidence: String
        let segmentID: String?
        let seconds: Double?
        let speaker: String?
        let possibleDelivery: Bool
        let generated: Bool

        func matches(_ row: TaskEntry) -> Bool {
            row.id == id && row.task.done != true && Self.signature(row) == signature
        }

        static func signature(_ row: TaskEntry) -> String {
            WorkspaceRevision.digest([row.task.text, row.owner.key, row.folderID ?? ""])
        }
    }

    var hasReview: Bool {
        !payload.projects.isEmpty || !payload.linkedNotes.isEmpty ||
            !payload.suggestedNotes.isEmpty || !payload.followUps.isEmpty
    }
}

enum OrganizerMode: String, CaseIterable {
    case automatic = "Automatic"
    case review = "Suggest only"
    case off = "Off"

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "meetingOrganizer") ?? "") ?? .automatic
    }
}

/// A snapshot of local data. Analysis runs away from the main actor and never
/// puts project history, calendars or old tasks into the enhancement prompt.
struct MeetingOrganizer: Sendable {
    let meetings: [Meeting]
    let projects: [Folder]
    let notes: NoteIndex
    let tasks: [TaskEntry]
    let history: [String: OrganizerState]

    private struct Candidate {
        let id: String
        var reasons: [String] = []
        var points = 0
        var direct = false
        var mentions = false
        var recurring = false
        mutating func add(_ reason: String, _ weight: Int) {
            points += weight
            reasons.append(reason)
        }
    }

    private struct Evidence {
        let text: String
        let segmentID: String?
        let seconds: Double?
        let speaker: String?
        let words: Set<String>
        let normalized: String
        let generated: Bool
    }

    private static let common: Set<String> = [
        "project", "proyecto", "client", "cliente", "review", "general", "team", "equipo",
        "notes", "notas", "meeting", "reunion", "update", "weekly", "semanal", "daily",
        "untitled", "sync", "status", "tasks", "tareas", "agenda", "follow", "next", "steps",
        "the", "and", "con", "del", "las", "los", "una", "para", "este", "que", "esta", "por",
        "send", "sent", "enviar", "envie", "enviado", "share", "shared", "finish", "complete",
        "done", "completed", "entregar", "entregado", "terminar", "hacer", "will", "you", "today",
        "hoy", "mañana", "manana", "monday", "lunes", "friday", "viernes", "already", "from",
    ]

    static func words(_ text: String) -> Set<String> {
        Set(MeetingAskService.queryKeywords(from: text)).subtracting(common)
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func contains(_ phrase: String, in text: String) -> Bool {
        !phrase.isEmpty && (" " + text + " ").contains(" " + phrase + " ")
    }

    /// The calendar can use a product's joined spelling while ASR splits it.
    private static func variants(_ name: String) -> [String] {
        let key = normalized(name)
        var variants = Set([key])
        let spaced = name.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
        variants.insert(normalized(spaced))
        if key.count >= 6 { variants.insert(key.replacingOccurrences(of: " ", with: "")) }
        return variants.filter { !$0.isEmpty }.sorted()
    }

    private static func person(_ name: String) -> String? {
        guard case .other = TaskOwner(name), !name.contains("@") else { return nil }
        let key = normalized(name)
        guard key.count >= 3, key.contains(where: \.isLetter),
              !["them", "system", "speaker", "other", "unknown", "ellos", "mic"].contains(key),
              !key.hasPrefix("speaker "), !key.hasPrefix("hablante "),
              !key.dropFirst().allSatisfy(\.isNumber) else { return nil }
        return key
    }

    static func series(_ meeting: Meeting) -> String? {
        guard let key = meeting.calendarEventID, !key.isEmpty else { return nil }
        if let hash = key.lastIndex(of: "#"), Int(key[key.index(after: hash)...]) != nil {
            return hash == key.startIndex ? nil : String(key[..<hash])
        }
        return key
    }

    func analyze(_ current: Meeting, segments: [TranscriptSegment], automatic: Bool) throws -> OrganizerState {
        var result = history[current.id] ?? OrganizerState(meetingID: current.id)
        let first = !result.payload.scanned
        var output = OrganizerState.Findings()
        output.scanned = true
        output.manuallyFiled = result.payload.manuallyFiled
        var people = Set(result.payload.people.compactMap(Self.person))
        people.formUnion(segments.compactMap { Self.person($0.speaker) })
        let currentTasks = tasks.filter { $0.meetingID == current.id }
        people.formUnion(currentTasks.compactMap { Self.person($0.owner.name) })
        output.people = people.sorted()
        var lines: [Evidence] = []
        var lookup: [String: [Int]] = [:]
        func add(_ text: String, segment: TranscriptSegment? = nil, generated: Bool = false) {
            let tokens = Self.words(text)
            guard !tokens.isEmpty else { return }
            for token in tokens { lookup[token, default: []].append(lines.count) }
            lines.append(Evidence(text: text, segmentID: segment?.id, seconds: segment?.startSeconds,
                                  speaker: segment?.speaker, words: tokens, normalized: Self.normalized(text), generated: generated))
        }
        for (index, segment) in segments.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            add(segment.text, segment: segment)
        }
        for line in current.notesMarkdown.split(whereSeparator: \.isNewline) { add(String(line)) }
        let directCount = lines.count
        for line in (current.enhancedNotesMarkdown ?? current.summary ?? "").split(whereSeparator: \.isNewline) {
            add(String(line), generated: true)
        }
        let title = Self.normalized(current.title)
        let notesText = Self.normalized(current.notesMarkdown)
        let summary = Self.normalized([current.summary, current.enhancedNotesMarkdown].compactMap { $0 }.joined(separator: " "))
        let topic = Self.words(current.title + " " + notesText + " " + summary)
            .union(currentTasks.flatMap { Self.words($0.task.text) })
        let allWords = topic.union(lookup.keys)
        let past = meetings.filter { $0.id != current.id && $0.createdAt < current.createdAt && $0.status == .ready }
        let pastIDs = Set(past.map(\.id))
        let previousTasks = tasks.filter { row in
            row.task.done != true && (row.task.addedAt ?? row.createdAt) < current.createdAt &&
                (row.meetingID.map(pastIDs.contains) ?? true)
        }

        func mentions(_ phrase: String) -> [Int] {
            guard let keyword = Self.words(phrase).sorted().first else { return [] }
            return (lookup[keyword] ?? []).filter { $0 < directCount && Self.contains(phrase, in: lines[$0].normalized) }
        }

        let groups = Dictionary(grouping: past, by: \.folderID)
        let tasksByProject = Dictionary(grouping: previousTasks, by: \.folderID)
        var candidates: [Candidate] = []
        let series = Self.series(current)
        let titles = PreMeetingBrief.significantTokens(from: PreMeetingBrief.normalizedTitle(title))
        if current.folderID == nil && !output.manuallyFiled {
            for project in projects {
                try Task.checkCancellation()
                let name = Self.normalized(project.name)
                guard !name.isEmpty else { continue }
                let previous = groups[project.id] ?? []
                let aliases = Self.variants(project.name)
                let named = aliases.contains { Self.contains($0, in: title) || Self.contains($0, in: notesText) }
                let heard = Set(aliases.flatMap(mentions))
                let inSummary = aliases.contains { Self.contains($0, in: summary) }
                let specific = !Self.words(name).isEmpty && name.count >= 4
                var candidate = Candidate(id: project.id)
                if series != nil && previous.contains(where: { Self.series($0) == series }) {
                    candidate.recurring = true
                    candidate.add("Same calendar series", 12)
                }
                if named || !heard.isEmpty || inSummary {
                    candidate.mentions = true
                    candidate.direct = specific && (named || (heard.count >= 2 && inSummary))
                    candidate.add(named ? "Project named in the title or notes" :
                        !heard.isEmpty ? "Project named in the conversation" : "Project named in the summary",
                        candidate.direct ? 9 : 4)
                }
                if !titles.isEmpty && previous.contains(where: { $0.isMeetingSource && Self.normalized($0.title) == title }) {
                    candidate.add("Same meeting title", 4)
                }
                var matchedPeople = Set<String>()
                var matchingWords = Set<String>()
                for item in previous where notes.info[item.id]?.archived != true {
                    if let names = history[item.id]?.payload.people { matchedPeople.formUnion(people.intersection(names)) }
                    let prior = item.title + " " + String((item.summary ?? item.notesMarkdown).prefix(1200))
                    let common = Self.words(prior).intersection(topic)
                    if common.count > matchingWords.count { matchingWords = common }
                }
                for row in tasksByProject[project.id] ?? [] {
                    if let owner = Self.person(row.owner.name), people.contains(owner) { matchedPeople.insert(owner) }
                    let common = Self.words(row.task.text).intersection(allWords)
                    if common.count > matchingWords.count { matchingWords = common }
                }
                if let name = matchedPeople.sorted().first {
                    candidate.add("Shared participant or owner · " + name.capitalized, 2)
                }
                if matchingWords.count >= 2 {
                    candidate.add("Related work · " + matchingWords.sorted().prefix(3).joined(separator: ", "), 3)
                }
                if candidate.points > 0 { candidates.append(candidate) }
            }
        }
        candidates.sort { $0.points != $1.points ? $0.points > $1.points : $0.id < $1.id }
        output.projects = candidates.prefix(3).map { .init(id: $0.id, reasons: $0.reasons) }
        // A person, topic overlap or generated summary alone cannot move anything.
        if automatic, first, let best = candidates.first, best.recurring || best.direct,
           !candidates.dropFirst().contains(where: { $0.recurring || $0.mentions || $0.points >= best.points - 2 }) {
            output.automaticProjectID = best.id
            output.projects = Array(output.projects.prefix(1))
        }
        if let prior = result.payload.automaticProjectID, prior == current.folderID {
            output.automaticProjectID = prior
            output.projects = result.payload.projects
        }
        let projectID = current.folderID ?? output.automaticProjectID
        output.linkedNotes = result.payload.linkedNotes.filter { notes.links[$0]?.contains(current.id) == true }
        if let projectID {
            let documents = (groups[projectID] ?? []).filter {
                !$0.isMeetingSource && notes.contains($0) && notes.info[$0.id]?.archived != true
            }
            let titles = Dictionary(grouping: documents, by: { Self.normalized($0.title) })
            for document in documents where notes.links[document.id]?.contains(current.id) != true {
                let key = Self.normalized(document.title)
                let tokens = Self.words(key)
                guard tokens.count >= 2 else { continue }
                let exact = Self.contains(key, in: notesText) || Self.contains(key, in: title) || !mentions(key).isEmpty
                if exact, automatic, first, titles[key]?.count == 1 {
                    output.linkedNotes.append(document.id)
                } else if exact || tokens.intersection(topic).count >= 3 {
                    output.suggestedNotes.append(document.id)
                }
            }
        }
        for row in previousTasks where row.folderID == projectID {
            try Task.checkCancellation()
            let words = Self.words(row.task.text)
            guard words.count >= 2 else { continue }
            let owner = Self.person(row.owner.name)
            let ownerWords = owner.map(Self.words) ?? []
            let possible = Set(words.flatMap { lookup[$0] ?? [] })
            var best: (line: Evidence, delivered: Bool, points: Int)?
            for index in possible.sorted() {
                let line = lines[index]
                let overlap = words.intersection(line.words)
                let shared = overlap.count
                guard shared >= 2 else { continue }
                let coversTask = shared * 2 >= words.count
                guard coversTask || (shared >= 3 && !line.generated) else { continue }
                let namesOwner = owner.map { Self.contains($0, in: line.normalized) || $0 == line.speaker.flatMap(Self.person) } ?? false
                let speaks = row.owner == .mine && TaskOwner(line.speaker) == .mine
                let ownerMatch = namesOwner || speaks
                guard projectID != nil || ownerMatch else { continue }
                // A short reference to a long commitment can be useful for
                // review. Require the owner and specific terms beyond their
                // name, and never infer delivery from this weaker signal.
                if !coversTask {
                    let terms = overlap.subtracting(ownerWords)
                    guard ownerMatch, terms.count >= 3, line.text.count <= 320,
                          terms.count(where: {
                              $0.count >= 5 && (lookup[$0]?.count ?? 0) <= max(2, lines.count / 20)
                          }) >= 2 else { continue }
                }
                let delivered = coversTask && !line.generated && line.text.count <= 320 &&
                    Self.delivery(line) && (ownerMatch || row.owner == .unassigned)
                guard delivered || shared >= 3 || ownerMatch else { continue }
                let points = shared + (delivered ? 20 : 0) + (ownerMatch ? 4 : 0) + (coversTask ? 2 : 0)
                if points > (best?.points ?? 0) { best = (line, delivered, points) }
            }
            if let best {
                output.followUps.append(.init(id: row.id, signature: OrganizerState.FollowUp.signature(row),
                    evidence: String(best.line.text.prefix(320)), segmentID: best.line.segmentID,
                    seconds: best.line.seconds, speaker: best.line.speaker, possibleDelivery: best.delivered, generated: best.line.generated))
            }
        }
        output.followUps.sort { $0.possibleDelivery && !$1.possibleDelivery }
        result.payload = output
        return result
    }

    private static func delivery(_ line: Evidence) -> Bool {
        guard !line.text.contains("?"), !line.text.contains("¿") else { return false }
        let words = Set(line.normalized.split(separator: " ").map(String.init))
        guard words.isDisjoint(with: ["not", "no", "never", "didn", "haven", "hasn", "isn", "won", "can", "cannot",
                                     "pending", "still", "will", "if", "would", "should", "could", "tomorrow",
                                     "sin", "pendiente", "nunca", "falta", "manana", "si", "cuando", "debe"]) else { return false }
        return !words.isDisjoint(with: ["sent", "shipped", "delivered", "published", "finished", "completed", "submitted",
                                       "uploaded", "approved", "signed", "paid", "shared", "deployed", "done",
                                       "envie", "envio", "enviamos", "enviado", "entregue", "entrego", "entregado",
                                       "publicado", "publique", "termine", "terminado", "completado", "aprobado",
                                       "firmado", "pagado", "subido", "compartido", "hecho", "listo"])
    }
}
