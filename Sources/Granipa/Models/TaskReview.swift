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
    let phrase: String

    private static let weekdays = ["sunday","monday","tuesday","wednesday","thursday","friday","saturday",
                                   "domingo","lunes","martes","miercoles","jueves","viernes","sabado"]
    private static let months = ["january","february","march","april","may","june","july","august","september","october","november","december",
                                 "enero","febrero","marzo","abril","mayo","junio","julio","agosto","septiembre","octubre","noviembre","diciembre"]
    /// "antes de las 12 del", "before 5 pm on": an hour belongs to its day.
    private static let hour =
        #"(?:antes del? |despues del? |a |al |hasta |sobre |hacia )(?:las? \d{1,2}(?:[:.]\d{2})?(?: y media| y cuarto)?(?: ?h(?:oras)?)?(?: de la (?:manana|tarde|noche))?|mediodia|medianoche|final) (?:del? |el )"# +
        #"|(?:la |el )?(?:manana|tarde|noche|mediodia) del? "# +
        #"|(?:before |after |by |at |around )(?:\d{1,2}(?::\d{2})?(?: ?[ap]\.?m\.?)?|noon|midnight|eod|end of (?:the )?day|(?:the )?end) (?:on |of )?"# +
        #"|(?:the )?(?:morning|afternoon|evening|night) of "#
    /// Words that tie a day to the task itself: "by Friday", "para el lunes".
    private static let lead =
        "(?:\(hour)" + #"|no later than |before |by |due |on |antes del? (?:el )?|para (?:el )?|el )"#
    private static let weekday = "(?:" + weekdays.joined(separator: "|") + ")"
    /// What can follow a day, so "the 3rd floor" and "to 3 clients" are not days.
    private static let end = #"(?= ?(?:$|[,.;:()]|(?:and|but|then|or|to|for|if|before|after|at|in|y|pero|o|a|para|si|antes|de|en)\b))"#
    private static let pattern: NSRegularExpression? = {
        let english = "(?:" + months.prefix(12).joined(separator: "|") + ")"
        let spanish = "(?:" + months.suffix(12).joined(separator: "|") + ")"
        let days = [
            #"\d{4}-\d{2}-\d{2}"#,
            #"(?:today|tomorrow)(?!['’]s)|(?:dia de )?hoy(?! en dia)"#,
            // Not "por la mañana", "esta mañana" or "pasado mañana".
            #"(?<!la )(?<!esta )(?<!pasado )(?:dia de )?manana"#,
            #"(?:\#(weekday),? )?\#(english) \d{1,2}(?:st|nd|rd|th)?(?:,? \d{4})?"#,
            #"(?:\#(weekday),? )?(?:dia )?\d{1,2} de \#(spanish)(?: (?:del? )?\d{4})?"#,
            #"(?<=\b\#(lead))(?:the \d{1,2}(?:st|nd|rd|th)\#(end)|dia \d{1,2}(?! de))"#,
            #"(?:within|in|en) [1-9]\d? (?:days?|dias?)"#,
            #"(?<=\b\#(lead))\#(weekday)"#,
        ]
        return try? NSRegularExpression(pattern: #"\b(?:\#(lead))?(\#(days.joined(separator: "|")))\b"#)
    }()
    /// A day only counts inside its own clause: "after finishing the page" says
    /// nothing about "today" in "send it today, after finishing the page".
    private static let clauseEnd = try? NSRegularExpression(pattern: #"[,.;:()\n—–]| (?:and|but|then|y|pero) "#)
    /// The day belongs to a condition, describes something else ("the payment
    /// of the 22nd") or is when something starts.
    private static let blocked = try? NSRegularExpression(pattern:
        #"\b(?:if|unless|when|whenever|once|whether|maybe|possibly|tentative|tentatively|not|no|before|after|"# +
        #"si|cuando|quizas|antes|despues|tras|hasta que|en cuanto|una vez)\b"# +
        // "the notes for the meeting with Ana on Monday"
        #"|\b(?:for|para) .*\b(?:meeting|call|demo|demonstration|presentation|launch|interview|event|fair|party|trip|visit|"# +
        #"reunion|llamada|demostracion|presentacion|lanzamiento|entrevista|evento|feria|fiesta|viaje|visita|cita)\b"# +
        #"|\b(?:from|since|starting|beginning|last|of|to|the|desde|del?|al) ?~?$"#)
    private static let blockedAfter = try? NSRegularExpression(pattern: #"^ (?:pasad|como referencia|as (?:a |the )?reference)"#)
    /// "May 15 or 16", "el lunes o martes", "15 y 16 de mayo": one of several.
    private static let severalAfter = try? NSRegularExpression(pattern:
        #"^ (?:or|o) (?:(?:by|on|before|el|para el|antes del) )?(?:the |dia )?(?:\d|\#(weekday)|today|tomorrow|hoy|manana|next|early|late|(?:a )?(?:principios|finales)|(?:the|la) (?:week|semana))"# +
        #"|^(?<=\d|\dst|\dnd|\drd|\dth)(?:[-–]\d| (?:to|and|a|al|y|[-–]) (?:el |the )?\d{1,2}(?:st|nd|rd|th)?\#(end))"#)
    private static let severalBefore = try? NSRegularExpression(pattern:
        #"\b(?:\#(weekday)|today|tonight|tomorrow|hoy|manana|esta noche) (?:or|o) $"#)
    private static let numberBefore = try? NSRegularExpression(pattern:
        #"(?:\b\d{1,2} (?:o|a|al)|\b(?:el|del|dia|entre|,) \d{1,2} y|\d ?[-–]) ?$"#)

    /// The one day the text gives for the task. Nothing when it gives none or
    /// several: the person decides.
    static func find(_ text: String, from anchor: TaskDay) -> Self? {
        guard let pattern, !text.contains("?") else { return nil }
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let whole = NSRange(plain.startIndex..., in: plain)
        func matches(_ expression: NSRegularExpression?, _ range: NSRange) -> Bool {
            expression?.firstMatch(in: plain, options: .withTransparentBounds, range: range) != nil
        }
        let found = pattern.matches(in: plain, range: whole).compactMap { match -> (day: TaskDay?, phrase: String, limit: Bool)? in
            let before = NSRange(location: 0, length: match.range.location)
            let after = NSRange(location: NSMaxRange(match.range), length: whole.length - NSMaxRange(match.range))
            let clause = clauseEnd?.matches(in: plain, range: before).last.map { NSMaxRange($0.range) } ?? 0
            guard let range = Range(match.range, in: plain), let dayRange = Range(match.range(at: 1), in: plain),
                  !matches(blocked, NSRange(location: clause, length: before.length - clause)),
                  !matches(blockedAfter, after) else { return nil }
            let words = String(plain[dayRange])
            let several = matches(severalAfter, after) || matches(severalBefore, before)
                || words.first?.isNumber == true && matches(numberBefore, before)
            let limit = ["hasta ", "until ", "through "].contains { plain[..<range.lowerBound].hasSuffix($0) }
            let phrase = Range(match.range, in: text).map { String(text[$0]) } ?? String(plain[range])
            return (several ? nil : day(words, from: anchor), phrase, limit)
        }
        // "redo the chart today, with data until May 6": today is the day.
        let days = found.contains { !$0.limit } ? found.filter { !$0.limit } : found
        guard let first = days.first, let day = first.day, days.allSatisfy({ $0.day == day }) else { return nil }
        return Self(day: day, phrase: first.phrase)
    }

    private static func day(_ phrase: String, from anchor: TaskDay) -> TaskDay? {
        let parts = phrase.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard let last = parts.last else { return nil }
        if let date = TaskDay(iso: last) { return date }
        if ["today", "hoy"].contains(last) { return anchor }
        if ["tomorrow", "manana"].contains(last) { return anchor.adding(days: 1) }
        let numbers = parts.compactMap { Int($0) ?? Int($0.dropLast(2)) }
        let today = TaskDay.calendar.dateComponents([.year, .month], from: anchor.date)
        guard let year = today.year, let thisMonth = today.month else { return nil }
        if let month = parts.first(where: months.contains), let index = months.firstIndex(of: month) {
            guard let date = numbers.first else { return nil }
            let years = numbers.count == 2 ? [numbers[1]] : [year, year + 1]
            let options = years.compactMap { TaskDay(iso: String(format: "%04d-%02d-%02d", $0, index % 12 + 1, date)) }
            guard let day = options.first(where: { $0 >= anchor }),
                  numbers.count == 2 || anchor.days(until: day) <= 180 else { return nil }
            return day
        }
        if let index = weekdays.firstIndex(of: last) {
            let weekday = TaskDay.calendar.component(.weekday, from: anchor.date) - 1
            let offset = (index % 7 - weekday + 7) % 7
            return offset == 0 ? nil : anchor.adding(days: offset)
        }
        guard let number = numbers.first else { return nil }
        if parts.count == 3 { return anchor.adding(days: number) }
        // "the 28th", "el día 22": the next one.
        return [(year, thisMonth), thisMonth == 12 ? (year + 1, 1) : (year, thisMonth + 1)]
            .compactMap { TaskDay(iso: String(format: "%04d-%02d-%02d", $0.0, $0.1, number)) }
            .first { $0 >= anchor }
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
                item.hint = TaskDateHint.find(task.text, from: start)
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
