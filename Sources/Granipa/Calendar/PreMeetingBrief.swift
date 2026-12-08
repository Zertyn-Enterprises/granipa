import Foundation

struct PreMeetingBrief: Equatable, Sendable {
    struct OpenTask: Equatable, Sendable, Identifiable {
        let index: Int
        let item: ActionItem
        var id: Int { index }
    }

    let meeting: Meeting
    let preview: String?
    let openTasks: [OpenTask]

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "meeting", "call", "sync", "weekly",
        "daily", "monthly", "biweekly", "standup", "check", "checkin", "catchup",
        "reunion", "llamada", "semanal", "diaria", "con", "para", "del", "las", "los", "una", "uno",
    ]

    /// Finds the most recent prior ready meeting belonging to the same recurring
    /// series or topic so the user gets context and open tasks before hitting Record.
    static func match(for event: CalendarMeeting, in meetings: [Meeting]) -> PreMeetingBrief? {
        let eventNorm = normalizedTitle(event.title)
        let eventTokens = significantTokens(from: eventNorm)
        guard !eventNorm.isEmpty else { return nil }

        var best: (meeting: Meeting, score: Double)?
        for candidate in meetings {
            guard candidate.status == .ready,
                candidate.createdAt < event.start,
                hasBriefContent(candidate)
            else { continue }

            let candNorm = normalizedTitle(candidate.title)
            guard !candNorm.isEmpty else { continue }

            let score: Double
            if candNorm == eventNorm {
                score = 2.0
            } else {
                let candTokens = significantTokens(from: candNorm)
                guard eventTokens.count >= 2, candTokens.count >= 2 else { continue }
                let overlap = eventTokens.intersection(candTokens).count
                guard overlap >= 2 else { continue }
                let ratio = Double(overlap) / Double(min(eventTokens.count, candTokens.count))
                guard ratio >= 0.6 else { continue }
                score = ratio
            }

            if let current = best {
                if score > current.score
                    || (abs(score - current.score) < 0.001 && candidate.createdAt > current.meeting.createdAt)
                {
                    best = (candidate, score)
                }
            } else {
                best = (candidate, score)
            }
        }

        guard let matched = best?.meeting else { return nil }
        let items = ActionItem.decodeList(from: matched.actionItemsJSON)
        let open = items.enumerated().compactMap { idx, item in
            item.done == true ? nil : OpenTask(index: idx, item: item)
        }
        return PreMeetingBrief(
            meeting: matched,
            preview: summaryPreview(for: matched),
            openTasks: open)
    }

    static func normalizedTitle(_ raw: String) -> String {
        let folded = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.letters.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func significantTokens(from normalized: String) -> Set<String> {
        Set(
            normalized
                .split(separator: " ")
                .map(String.init)
                .filter { $0.count >= 2 && !stopWords.contains($0) })
    }

    private static func hasBriefContent(_ meeting: Meeting) -> Bool {
        if summaryPreview(for: meeting) != nil { return true }
        return ActionItem.decodeList(from: meeting.actionItemsJSON).contains { $0.done != true }
    }

    private static func summaryPreview(for meeting: Meeting) -> String? {
        if let s = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            return s
        }
        let source = meeting.enhancedNotesMarkdown ?? meeting.notesMarkdown
        for line in source.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let clean = trimmed.drop(while: { $0 == "-" || $0 == "*" || $0 == "•" || $0 == " " })
            if !clean.isEmpty { return String(clean) }
        }
        return nil
    }
}
