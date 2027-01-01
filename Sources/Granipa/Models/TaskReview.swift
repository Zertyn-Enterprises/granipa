import Foundation

extension TaskDay {
    func adding(days: Int) -> Self {
        Self(Self.calendar.date(byAdding: .day, value: days, to: date) ?? date)
    }

    func days(until other: Self) -> Int {
        Self.calendar.dateComponents([.day], from: date, to: other.date).day ?? 0
    }

    var shortLabel: String {
        if Self.calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// A hint is never written to the calendar without a decision. Relative dates
/// refer to the original commitment, even after reopening an old meeting.
struct TaskDateHint: Sendable, Equatable {
    let day: TaskDay
    /// The words that name the day. Nil when the notes program gave it.
    var phrase: String?

    var help: String { phrase.map { "Mentioned as “\($0)”" } ?? "" }

    private static let weekdays = ["sunday","monday","tuesday","wednesday","thursday","friday","saturday",
                                   "domingo","lunes","martes","miercoles","jueves","viernes","sabado"]
    private static let months = ["january","february","march","april","may","june","july","august","september","october","november","december",
                                 "enero","febrero","marzo","abril","mayo","junio","julio","agosto","septiembre","octubre","noviembre","diciembre"]
    private static let pattern = try? NSRegularExpression(pattern:
        #"\b(?:(?:by |due |on |para (?:el )?|el )?(?:\d{4}-\d{2}-\d{2}|today|tomorrow|hoy|manana)|(?:within|in|en) [1-9]\d? (?:days?|dias?)|(?:by |due |on |para (?:el )?|el )(?:"# +
        weekdays.joined(separator: "|") + #")|(?:by |due |on )?(?:"# +
        months.prefix(12).joined(separator: "|") + #") \d{1,2}(?:,? \d{4})?|(?:para (?:el )?|el )?\d{1,2} de (?:"# +
        months.suffix(12).joined(separator: "|") + #")(?: (?:de )?\d{4})?)\b"#)
    private static let conditional = try? NSRegularExpression(pattern:
        #"\b(if|unless|when|maybe|possibly|si|cuando|quizas|tentative|not|no|last|yesterday|ayer|pasado|pasada|antes|despues|before|after|desde|hasta que)\b"#)

    /// Other ways of naming a day, too loose to propose one: "… or Tuesday",
    /// "18 or …", "the 18th", "18 Mar", "18/3", "tonight". The groups hold the
    /// weekday, the numbers or the words for today.
    private static let mention: NSRegularExpression? = {
        let days = weekdays.joined(separator: "|")
        let full = months.joined(separator: "|")
        let short = "jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|ene|abr|ago|dic"
        let numberFirst = months.filter { $0 != "may" }.joined(separator: "|") + "|" + short
        let nth = "(?:st|nd|rd|th)"
        let join = "(?: (?:o|u|y|e|al?|or|and|to|through) |[-–/])"
        // A number only names a day where no noun follows: not "the 2nd draft".
        let end = #"(?= ?(?:$|[;!)]|[.,:](?![\dºª])|(?:para|at|a las|con|(?:o|y|or|and) (?:el|on|by|hoy|manana|today|tomorrow))\b))"#
        let ways: [String] = [
            #"\b(\#(days))\b"#,
            #"\b(tonight|this (?:morning|afternoon|evening)|esta (?:tarde|noche))\b"#,
            #"(?<![\d:.,/-])\b(\d{1,2})\#(join)(?:el )?(?=\d{1,2} de (?:\#(full))\b)"#,
            #"\b(?:\#(full)) \d{1,2}\#(join)(?:the )?(\d{1,2})\#(nth)?\#(end)"#,
            #"(?<=\bde (?:\#(full)))\#(join)(?:el )?(\d{1,2})\#(end)"#,
            #"\b(\d{1,2})\#(nth)? (?:of |de )?(?:\#(numberFirst))\b"#,
            #"\b(\d{1,2})\#(nth)? (?:of )?may\b\#(end)"#,
            #"\b(?:\#(full)|\#(short)) (\d{1,2})\#(nth)?\b"#,
            #"\b(?:(?:on|by|due) the (\d{1,2})\#(nth)|dia (\d{1,2}))\b(?!/)"#,
            #"\b(?:el (\d{1,2})|(?:the )?(\d{1,2})\#(nth))\#(end)"#,
            #"\b(?:el|dia|on|by|due) (\d{1,2}/\d{1,2})\b|\b(\d{1,2}/\d{1,2})/\d{2,4}\b"#,
        ]
        return try? NSRegularExpression(pattern: ways.joined(separator: "|"))
    }()

    /// Whether the text names a day besides `day`. The same one said twice,
    /// as in "Friday the 20th", is still one.
    private static func namesAnother(_ plain: String, text: String, than day: TaskDay, anchor: TaskDay) -> Bool {
        guard let mention else { return false }
        let parts = TaskDay.calendar.dateComponents([.weekday, .day], from: day.date)
        return mention.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).contains { match in
            guard let group = (1..<match.numberOfRanges).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }),
                  let range = Range(group, in: plain) else { return false }
            let word = String(plain[range])
            if let index = weekdays.firstIndex(of: word) {
                // Domingo is also a person.
                if word == "domingo", Range(group, in: text).map({ text[$0].first?.isUppercase == true }) == true { return false }
                return index % 7 + 1 != parts.weekday
            }
            let numbers = word.split(separator: "/").compactMap { Int($0) }
            return numbers.isEmpty ? day != anchor : !numbers.contains(parts.day ?? 0)
        }
    }

    static func find(_ text: String, from anchor: TaskDay) -> Self? {
        guard let pattern, let conditional else { return nil }
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let range = NSRange(plain.startIndex..., in: plain)
        let matches = pattern.matches(in: plain, range: range)
        guard matches.count == 1, let match = matches.first, let r = Range(match.range, in: plain),
              conditional.firstMatch(in: plain, range: range) == nil,
              !plain.contains("?"), !plain.contains("pasado manana"), !plain.contains("por la manana"),
              !plain.contains("de la manana"), !plain.contains("esta manana") else { return nil }
        let phrase = String(plain[r])
        let parts = phrase.replacingOccurrences(of: ",", with: "").split(separator: " ").map(String.init)
        guard let last = parts.last else { return nil }
        let day: TaskDay
        if let date = TaskDay(iso: last) { day = date }
        else if ["today", "hoy"].contains(last) { day = anchor }
        else if ["tomorrow", "manana"].contains(last) { day = anchor.adding(days: 1) }
        else if let index = weekdays.firstIndex(of: last) {
            let weekday = TaskDay.calendar.component(.weekday, from: anchor.date) - 1
            let offset = (index % 7 - weekday + 7) % 7
            guard offset != 0 else { return nil }
            day = anchor.adding(days: offset)
        } else if let month = parts.first(where: months.contains), let index = months.firstIndex(of: month) {
            let numbers = parts.compactMap { Int($0) }
            guard let date = numbers.first else { return nil }
            let year = TaskDay.calendar.component(.year, from: anchor.date)
            let years = numbers.count == 2 ? [numbers[1]] : [year, year + 1]
            let options = years.compactMap { TaskDay(iso: String(format: "%04d-%02d-%02d", $0, index % 12 + 1, date)) }
            guard let candidate = options.first(where: { $0 >= anchor }),
                  numbers.count == 2 || anchor.days(until: candidate) <= 180 else { return nil }
            day = candidate
        } else if parts.count == 3, let days = Int(parts[1]) {
            day = anchor.adding(days: days)
        } else { return nil }
        guard !namesAnother(plain, text: text, than: day, anchor: anchor) else { return nil }
        return Self(day: day, phrase: Range(match.range, in: text).map { String(text[$0]) } ?? phrase)
    }
}

enum ReviewReason: String, CaseIterable, Sendable {
    case overdue, dueToday, followUp, delivery, dateHint, stale, duplicate

    /// The reasons a person has to settle, in the order to settle them.
    static let decisions: [Self] = [.delivery, .dateHint, .duplicate]

    var title: String {
        switch self {
        case .overdue: "Overdue"
        case .dueToday: "Due today"
        case .followUp: "Follow up"
        case .delivery: "Possibly done"
        case .dateHint: "Suggested date"
        case .stale: "No recent update"
        case .duplicate: "Possible repeat"
        }
    }
}

struct TaskReview: Sendable {
    struct Mention: Sendable {
        let meetingID: String
        let date: Date
        let evidence: OrganizerState.FollowUp
    }

    struct Item: Sendable {
        var reason: ReviewReason?
        var mention: Mention?
        var hint: TaskDateHint?
        var duplicate: TaskEntry.ID?
        var groupedWith: TaskEntry.ID?
        var repeats: [TaskEntry.ID] = []
        var idleDays: Int
        var sortDay: TaskDay?
    }

    let today: TaskDay
    private(set) var items: [TaskEntry.ID: Item] = [:]
    private(set) var counts: [ReviewReason: Int] = [:]
    /// Days without news before a task counts as stale.
    static let interval = 7

    init(entries: [TaskEntry], today: TaskDay, interval: Int, mentions: [TaskEntry.ID: Mention] = [:]) {
        self.today = today
        struct Key: Hashable { let project: String?; let owner: String; let text: String }
        var seen: [Key: TaskEntry.ID] = [:]
        let articles: Set<Substring> = ["a", "an", "the", "el", "la", "los", "las", "un", "una"]
        let open = entries.filter { $0.task.done != true }
        for row in open.sorted(by: { ($0.task.addedAt ?? $0.createdAt) < ($1.task.addedAt ?? $1.createdAt) }) {
            let task = row.task
            let start = TaskDay(task.addedAt ?? row.createdAt)
            let mention = mentions[row.id]
            let last = max(start, task.reviewedOn ?? start, mention.map { TaskDay($0.date) } ?? start)
            let age = max(0, last.days(until: today))
            var item = Item(mention: mention, idleDays: age, sortDay: last)
            // Keep owners, project, numbers and negation. A different word
            // order is only a hint, never a reason to merge or close a task.
            let normalized = MeetingOrganizer.normalized(task.text)
            let words = normalized.split(separator: " ").filter { !articles.contains($0) }
            let key = Key(project: row.folderID, owner: row.owner.key,
                          text: words.count >= 4 ? words.sorted().joined(separator: " ") : normalized)
            if key.text.count >= 12, row.owner != .unassigned {
                if let original = seen[key], original != row.id {
                    item.duplicate = original
                    if task.reviewWith == original {
                        item.groupedWith = original
                        items[original]?.repeats.append(row.id)
                    }
                } else { seen[key] = row.id }
            }
            if task.due == nil && task.reviewedOn == nil {
                if let proposed = task.proposedDue {
                    // The day goes with the words it was given for.
                    if let day = proposed.day, day >= start, task.original.map({ $0.text == task.text }) ?? true {
                        item.hint = TaskDateHint(day: day)
                    }
                } else {
                    item.hint = TaskDateHint.find(task.text, from: start)
                }
            }
            if let due = task.due, due <= today {
                item.reason = due < today ? .overdue : .dueToday
                item.sortDay = due
            } else if let follow = task.followUp, follow <= today {
                item.reason = .followUp
                item.sortDay = follow
            } else if let mention, mention.evidence.possibleDelivery,
                      task.reviewedOn.map({ $0 < TaskDay(mention.date) }) ?? true {
                item.reason = .delivery
                item.sortDay = TaskDay(mention.date)
            } else if let hint = item.hint, task.followUp == nil {
                item.reason = .dateHint
                item.sortDay = hint.day
            } else if item.groupedWith != nil {
                // Group inactivity only. Never suppress a deadline, follow-up or delivery.
                item.reason = nil
            } else if item.duplicate != nil && task.reviewedOn == nil && task.nextDay == nil {
                item.reason = .duplicate
            } else if age >= interval && task.nextDay == nil {
                item.reason = .stale
            }
            if let reason = item.reason { counts[reason, default: 0] += 1 }
            items[row.id] = item
        }
    }
}
