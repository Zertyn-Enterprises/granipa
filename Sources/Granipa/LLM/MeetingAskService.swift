import Foundation
import GRDB

struct AskCitation: Codable, Equatable, Hashable, Sendable, Identifiable {
    let label: String
    let seconds: Double
    let meetingID: String?
    let meetingTitle: String?

    var id: String { "\(meetingID ?? "self")|\(Int(seconds.rounded()))|\(label)" }
}

struct AskThread: Codable, Identifiable, Equatable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "askThread"

    var id: String
    var scopeKey: String
    var meetingID: String?
    var title: String
    var scopeTitle: String
    var createdAt: Date
    var updatedAt: Date

    static func meetingScopeKey(_ meetingID: String) -> String { "meeting:\(meetingID)" }
    static func libraryScopeKey(folderID: String?) -> String {
        folderID.map { "folder:\($0)" } ?? "library:all"
    }
}

struct AskMessageRecord: Codable, Identifiable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "askMessage"

    var id: String
    var threadID: String
    var question: String
    var answer: String
    var citationsJSON: String?
    var elapsedSeconds: Double?
    var providerID: String?
    var createdAt: Date

    func toExchange() -> AskExchange {
        let decoded: [AskCitation] = citationsJSON
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([AskCitation].self, from: $0) } ?? []
        return AskExchange(
            id: id,
            question: question,
            answer: answer,
            citations: decoded,
            isStreaming: false,
            elapsedSeconds: elapsedSeconds,
            providerID: providerID,
            error: nil)
    }
}

struct AskExchange: Identifiable, Equatable, Sendable {
    let id: String
    let question: String
    var answer: String
    var citations: [AskCitation]
    var isStreaming: Bool
    var elapsedSeconds: Double? = nil
    var providerID: String? = nil
    var error: String?
}

/// Extracts and linkifies `[MM:SS]` / `[H:MM:SS]` and cross-meeting `[#1 12:34]`
/// timestamp citations inside LLM Markdown responses.
enum CitationParser {
    static let urlScheme = "granipa-cite"

    private nonisolated(unsafe) static let timestampRegex =
        /\[(?:(?<h>\d{1,2}):)?(?<m>\d{1,2}):(?<s>\d{2})\]/
    private nonisolated(unsafe) static let libraryRegex =
        /\[#(?<idx>\d{1,2})(?:\s+(?:(?<h>\d{1,2}):)?(?<m>\d{1,2}):(?<s>\d{2}))?\]/

    static func extractTimestamps(from text: String, maxDuration: Double? = nil) -> [AskCitation] {
        var seen = Set<Int>()
        var citations: [AskCitation] = []
        for match in text.matches(of: timestampRegex) {
            guard let (total, label) = parseStamp(
                h: match.output.h, m: match.output.m, s: match.output.s, maxDuration: maxDuration),
                seen.insert(total).inserted
            else { continue }
            citations.append(
                AskCitation(label: label, seconds: Double(total), meetingID: nil, meetingTitle: nil))
        }
        return citations
    }

    static func extractLibraryCitations(from text: String, meetings: [Meeting]) -> [AskCitation] {
        var seen = Set<String>()
        var results: [AskCitation] = []
        for match in text.matches(of: libraryRegex) {
            guard let index = Int(match.output.idx), index >= 1, index <= meetings.count else { continue }
            let meeting = meetings[index - 1]
            let parsed = match.output.m.flatMap { m in
                match.output.s.flatMap { s in parseStamp(h: match.output.h, m: m, s: s, maxDuration: nil) }
            }
            let secs = parsed?.seconds ?? 0
            guard seen.insert("\(meeting.id)|\(secs)").inserted else { continue }
            let label = parsed.map { "\(meeting.title) · \($0.label)" } ?? meeting.title
            results.append(
                AskCitation(
                    label: label, seconds: Double(secs),
                    meetingID: meeting.id, meetingTitle: meeting.title))
        }
        return results
    }

    /// Rewrites `[12:34]` citations into clickable `granipa-cite://t/754` Markdown links.
    static func linkifyTimestamps(in text: String, maxDuration: Double? = nil) -> String {
        text.replacing(timestampRegex) { match in
            guard let (total, label) = parseStamp(
                h: match.output.h, m: match.output.m, s: match.output.s, maxDuration: maxDuration)
            else { return String(text[match.range]) }
            return "[\(label)](\(urlScheme)://t/\(total))"
        }
    }

    /// Rewrites `[#1 12:34]` or `[#1]` into clickable `granipa-cite://m/1/754` Markdown links.
    static func linkifyLibraryCitations(in text: String, meetingCount: Int) -> String {
        text.replacing(libraryRegex) { match in
            guard let index = Int(match.output.idx), index >= 1, index <= meetingCount else {
                return String(text[match.range])
            }
            let parsed = match.output.m.flatMap { m in
                match.output.s.flatMap { s in parseStamp(h: match.output.h, m: m, s: s, maxDuration: nil) }
            }
            let secs = parsed?.seconds ?? 0
            let display = parsed.map { "#\(index) \($0.label)" } ?? "#\(index)"
            return "[\(display)](\(urlScheme)://m/\(index)/\(secs))"
        }
    }

    private static func parseStamp(
        h: Substring?, m: Substring, s: Substring, maxDuration: Double?
    ) -> (seconds: Int, label: String)? {
        let hours = h.flatMap { Int($0) } ?? 0
        guard let minutes = Int(m), let seconds = Int(s),
            seconds < 60, hours > 0 ? minutes < 60 : minutes < 600
        else { return nil }
        let total = hours * 3600 + minutes * 60 + seconds
        if let maxDuration, maxDuration.isFinite, maxDuration > 0, Double(total) > maxDuration + 15 {
            return nil
        }
        let label = hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
        return (total, label)
    }
}

enum MeetingAskService {
    /// Relevant-excerpt budget for `Fast` / `Part` single-meeting queries (~5k tokens).
    static let partContextCharacters = 20_000
    /// Verbatim budget for `Full` single-meeting queries (~100k tokens ≈ 6.5 hours of speech).
    static let fullContextCharacters = 400_000
    /// Cross-meeting (`Ask AI`) budgets.
    static let libraryPartContextCharacters = 24_000
    static let libraryFullContextCharacters = 160_000
    /// Expanded cross-meeting budgets when the user pins specific meetings (`+ Meetings`).
    static let libraryPinnedPartContextCharacters = 48_000
    static let libraryPinnedFullContextCharacters = 400_000
    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "what", "were", "was", "are", "how", "why", "who", "when",
        "where", "which", "that", "this", "from", "have", "has", "had", "did", "does", "about",
        "into", "any", "all", "can", "could", "would", "should", "they", "them", "their", "our",
        "your", "meeting", "said", "talk", "talked", "que", "como", "para", "con", "los", "las",
        "una", "uno", "del", "por", "sobre", "cual", "quien", "cuando", "donde", "fue", "son",
        "hay", "esta", "este", "esto", "reunion", "dijo", "hablo",
    ]

    static let starterQuestions: [String] = [
        "What were the key decisions?",
        "Any open risks or blockers?",
        "What are the main follow-ups?",
    ]

    static let libraryStarterQuestions: [String] = [
        "Summarize decisions this week",
        "What open tasks mention deadlines?",
        "Any recurring blockers?",
    ]

    static func transcriptStats(segments: [TranscriptSegment]) -> (characters: Int, words: Int) {
        var chars = 0
        var words = 0
        for seg in segments {
            chars += seg.text.count + seg.speaker.count + 10
            words += seg.text.split(whereSeparator: \.isWhitespace).count
        }
        return (chars, words)
    }

    static func actionItemsText(for meeting: Meeting) -> String {
        let items = ActionItem.decodeList(from: meeting.actionItemsJSON)
        guard !items.isEmpty else { return "" }
        return items.map { item in
            let box = item.done == true ? "[x]" : "[ ]"
            if let owner = item.owner?.trimmingCharacters(in: .whitespacesAndNewlines),
                !owner.isEmpty
            {
                return "- \(box) \(item.text) (\(owner))"
            }
            return "- \(box) \(item.text)"
        }.joined(separator: "\n")
    }

    static func buildMeetingPrompt(
        meeting: Meeting,
        segments: [TranscriptSegment],
        question: String,
        history: [AskExchange] = [],
        vocabulary: [String] = [],
        fast: Bool = true,
        transcriptScope: AskTranscriptScope? = nil
    ) -> String {
        let scope = transcriptScope ?? (fast ? .relevant : .full)
        let isFull = scope == .full
        let limit = isFull ? fullContextCharacters : partContextCharacters
        let ordered = segments.sorted { $0.startSeconds < $1.startSeconds }
        let fullTranscript = EnhancementService.transcriptText(segments: ordered)
        let isCompleteTranscript = fullTranscript.count <= limit
        let boundedTranscript = isCompleteTranscript
            ? fullTranscript
            : selectRelevantTranscript(segments: ordered, question: question, limit: limit)

        let notes = meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let enhanced = meeting.enhancedNotesMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tasks = actionItemsText(for: meeting)
        let vocabSection = Glossary.promptSection(terms: vocabulary)

        let enhancedLimit = isFull ? 24_000 : 4_000
        let notesLimit = isFull ? 20_000 : 3_000
        let tasksLimit = isFull ? 12_000 : 2_000
        let historyTurns = isFull ? 6 : 3

        var historySection = ""
        let prior = history.filter { !$0.answer.isEmpty && $0.error == nil }.suffix(historyTurns)
        if !prior.isEmpty {
            let lines = prior.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            historySection = "\n## Previous Q&A\n\(lines)\n"
        }

        let rules = isCompleteTranscript
            ? "Rules: be thorough and structured when asked for documents, briefs, or full synthesis, and concise for quick questions; direct and zero filler. Cite transcript timestamps as [12:34]. Reply in the question's language. Plain Markdown. If a detail is absent from the meeting, say so plainly."
            : "Rules: direct, factual, no filler. Cite transcript timestamps as [12:34]. Reply in the question's language. Plain Markdown. Only relevant transcript excerpts were provided — if a detail is missing, note that it wasn't found in the provided excerpts."

        let transcriptHeader: String
        if boundedTranscript.isEmpty {
            transcriptHeader = "## Transcript"
        } else if isCompleteTranscript {
            transcriptHeader = "## Transcript (complete)"
        } else if isFull {
            transcriptHeader = "## Transcript (trimmed — \(boundedTranscript.count) of \(fullTranscript.count) chars)"
        } else {
            transcriptHeader = "## Transcript (relevant excerpts — \(boundedTranscript.count) of \(fullTranscript.count) chars)"
        }

        return """
            Answer using ONLY this meeting's evidence.
            \(rules)
            \(vocabSection)
            ## Meeting
            Title: \(meeting.title) · Date: \(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))
            \(summary.isEmpty ? "" : "\n## Summary\n\(summary)\n")
            \(enhanced.isEmpty ? "" : "\n## AI Notes\n\(String(enhanced.prefix(enhancedLimit)))\n")
            \(tasks.isEmpty ? "" : "\n## Action Items\n\(String(tasks.prefix(tasksLimit)))\n")
            \(notes.isEmpty ? "" : "\n## User notes\n\(String(notes.prefix(notesLimit)))\n")
            \(transcriptHeader)
            \(boundedTranscript.isEmpty ? "(no transcript)" : boundedTranscript)
            \(historySection)
            ## Question
            \(question)
            """
    }

    static func buildLibraryPrompt(
        meetings: [Meeting],
        excerptsByMeeting: [String: String],
        scopeTitle: String,
        question: String,
        vocabulary: [String] = [],
        fast: Bool = true,
        transcriptScope: AskTranscriptScope? = nil,
        pinned: Bool = false
    ) -> String {
        let scope = transcriptScope ?? (fast ? .relevant : .full)
        let isFull = scope == .full
        let vocabSection = Glossary.promptSection(terms: vocabulary)
        let totalBudget: Int
        if pinned {
            totalBudget = isFull ? libraryPinnedFullContextCharacters : libraryPinnedPartContextCharacters
        } else {
            totalBudget = isFull ? libraryFullContextCharacters : libraryPartContextCharacters
        }
        let perMeetingBudget = max(1_200, totalBudget / max(1, meetings.count))
        var blocks: [String] = []
        blocks.reserveCapacity(meetings.count)
        for (offset, meeting) in meetings.enumerated() {
            let date = meeting.createdAt.formatted(date: .abbreviated, time: .omitted)
            var body = ""
            if let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
                !summary.isEmpty
            {
                body += "Summary: \(summary)\n"
            }
            if let enhanced = meeting.enhancedNotesMarkdown?
                .trimmingCharacters(in: .whitespacesAndNewlines), !enhanced.isEmpty
            {
                body += "Notes:\n\(enhanced)\n"
            } else {
                let raw = meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { body += "Notes:\n\(raw)\n" }
            }
            let tasks = actionItemsText(for: meeting)
            if !tasks.isEmpty {
                body += "Action items:\n\(tasks)\n"
            }
            if let excerpt = excerptsByMeeting[meeting.id], !excerpt.isEmpty {
                body += "Transcript:\n\(excerpt)\n"
            }
            blocks.append("### [#\(offset + 1)] \(meeting.title) (\(date))\n\(String(body.prefix(perMeetingBudget)))")
        }

        let rules = isFull
            ? "Rules: thorough when asked for documents or cross-meeting synthesis, concise for quick lookups; direct and factual. Always cite sources as [#1] or [#1 12:34]. Reply in the question's language. Plain Markdown. If absent, say so plainly."
            : "Rules: concise, direct, factual. Always cite sources as [#1] or [#1 12:34]. Reply in the question's language. Plain Markdown. If absent, say so plainly."

        return """
            Answer across meetings in "\(scopeTitle)" using ONLY the evidence below.
            \(rules)
            \(vocabSection)
            ## Meetings
            \(blocks.joined(separator: "\n\n"))

            ## Question
            \(question)
            """
    }

    /// Selects and budgets cross-meeting context. When `pinnedIDs` is non-empty,
    /// skips FTS5 auto-ranking and allocates the expanded pinned character budget
    /// directly across the user's chosen meetings.
    static func gatherLibraryContext(
        question: String,
        scopedMeetings: [Meeting],
        pinnedIDs: Set<String> = [],
        limit: Int,
        full: Bool,
        database: AppDatabase?
    ) -> ([Meeting], [String: String]) {
        if !pinnedIDs.isEmpty {
            let ordered = scopedMeetings.filter { pinnedIDs.contains($0.id) }
            let totalBudget = full ? libraryPinnedFullContextCharacters : libraryPinnedPartContextCharacters
            let perMeetingSlot = totalBudget / max(1, ordered.count)
            let transcriptBudget = max(4_000, perMeetingSlot - 4_000)
            var excerpts: [String: String] = [:]
            if let db = database {
                for m in ordered {
                    let finals = (try? db.fetchSegments(meetingID: m.id, finalOnly: true, includeWords: false)) ?? []
                    let segs = finals.isEmpty
                        ? ((try? db.fetchSegments(meetingID: m.id, finalOnly: false, includeWords: false)) ?? [])
                        : finals
                    if !segs.isEmpty {
                        excerpts[m.id] = selectRelevantTranscript(
                            segments: segs, question: question, limit: transcriptBudget)
                    }
                }
            }
            return (ordered, excerpts)
        }

        let byID = Dictionary(scopedMeetings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [Meeting] = []
        var seen = Set<String>()

        if let db = database {
            for kw in queryKeywords(from: question).prefix(4) {
                guard let ids = try? db.matchingMeetingIDs(keyword: kw) else { continue }
                for id in ids {
                    guard let meeting = byID[id], seen.insert(id).inserted else { continue }
                    ordered.append(meeting)
                    if ordered.count >= limit { break }
                }
                if ordered.count >= limit { break }
            }
        }
        for meeting in scopedMeetings where ordered.count < limit && seen.insert(meeting.id).inserted {
            ordered.append(meeting)
        }

        var excerpts: [String: String] = [:]
        if let db = database {
            for m in ordered {
                let hasNotes = !(m.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    || m.hasEnhancedNotes
                let charBudget = hasNotes ? (full ? 4_000 : 1_200) : (full ? 8_000 : 2_400)
                if let segs = try? db.fetchSegments(meetingID: m.id, finalOnly: true, includeWords: false), !segs.isEmpty {
                    excerpts[m.id] = selectRelevantTranscript(
                        segments: segs, question: question, limit: charBudget)
                }
            }
        }
        return (ordered, excerpts)
    }

    /// Selects the highest-signal transcript windows matching the question when
    /// the full transcript exceeds `limit`, keeping prompt size tight and latency low.
    static func selectRelevantTranscript(
        segments: [TranscriptSegment],
        question: String,
        limit: Int
    ) -> String {
        let ordered = segments.sorted { $0.startSeconds < $1.startSeconds }
        let full = EnhancementService.transcriptText(segments: ordered)
        guard full.count > limit else { return full }

        let keywords = queryKeywords(from: question)
        guard !keywords.isEmpty else {
            return truncateMiddle(full, limit: limit)
        }

        let scored: [(index: Int, score: Int)] = ordered.enumerated().compactMap { idx, seg in
            let haystack = "\(seg.speaker) \(seg.text)"
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .lowercased()
            var hits = 0
            for kw in keywords where haystack.contains(kw) {
                hits += kw.count >= 6 ? 2 : 1
            }
            return hits > 0 ? (idx, hits) : nil
        }
        guard !scored.isEmpty else {
            return truncateMiddle(full, limit: limit)
        }

        var included = Set<Int>()
        for edge in 0..<min(2, ordered.count) { included.insert(edge) }
        for edge in max(0, ordered.count - 2)..<ordered.count { included.insert(edge) }

        let ranked = scored.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.index < $1.index
        }
        var approxChars = included.reduce(0) { $0 + ordered[$1].text.count + 24 }
        for entry in ranked {
            let low = max(0, entry.index - 2)
            let high = min(ordered.count - 1, entry.index + 2)
            for i in low...high where !included.contains(i) {
                let cost = ordered[i].text.count + 24
                if approxChars + cost > limit { break }
                included.insert(i)
                approxChars += cost
            }
            if approxChars >= limit { break }
        }

        let sortedIndices = included.sorted()
        var parts: [String] = []
        var prev: Int?
        for idx in sortedIndices {
            if let p = prev, idx > p + 1 {
                parts.append("[…]")
            }
            parts.append(EnhancementService.transcriptText(segments: [ordered[idx]]))
            prev = idx
        }
        return String(parts.joined(separator: "\n").prefix(limit))
    }

    static func queryKeywords(from question: String) -> [String] {
        let folded = question
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let cleaned = folded.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
        }
        var seen = Set<String>()
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { $0.count >= 3 && !stopWords.contains($0) && seen.insert($0).inserted }
    }

    private static func truncateMiddle(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let headCount = Int(Double(limit) * 0.6)
        let tailCount = limit - headCount
        return "\(text.prefix(headCount))\n\n[… middle truncated …]\n\n\(text.suffix(tailCount))"
    }
}

/// Converts Ask AI Markdown responses into actionable deliverables (extracted tasks, clean titles).
enum AskDeliverables {
    private static let nonOwnerLabels: Set<String> = [
        "note", "nota", "notes", "notas", "summary", "resumen", "goal", "objetivo",
        "deadline", "plazo", "risk", "riesgo", "decision", "context", "contexto",
        "budget", "importe", "step", "paso", "action", "accion", "acción", "key", "clave",
    ]

    /// Extracts actionable checklist or bullet items from an Ask AI Markdown answer.
    /// Prefers explicit `- [ ]` checkboxes when present; otherwise extracts concise
    /// list items while skipping section headers and code blocks.
    static func extractActionItems(from markdown: String) -> [ActionItem] {
        var checkboxItems: [ActionItem] = []
        var bulletItems: [ActionItem] = []
        var inFence = false

        for rawLine in markdown.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            guard !inFence, !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix(">") else {
                continue
            }

            if let checkbox = parseCheckboxLine(trimmed) {
                checkboxItems.append(checkbox)
                continue
            }
            if let bullet = parseBulletLine(trimmed) {
                bulletItems.append(bullet)
            }
        }

        let source = checkboxItems.isEmpty ? bulletItems : checkboxItems
        var seen = Set<String>()
        var unique: [ActionItem] = []
        for item in source {
            let key = item.text.lowercased()
            guard seen.insert(key).inserted else { continue }
            unique.append(item)
            if unique.count >= 25 { break }
        }
        return unique
    }

    private static func parseCheckboxLine(_ line: String) -> ActionItem? {
        for prefix in ["- [ ] ", "* [ ] ", "- [x] ", "* [x] ", "- [X] ", "* [X] "] {
            if line.hasPrefix(prefix) {
                let done = prefix.contains("x") || prefix.contains("X")
                let body = String(line.dropFirst(prefix.count))
                return buildItem(from: body, done: done ? true : nil)
            }
        }
        return nil
    }

    private static func parseBulletLine(_ line: String) -> ActionItem? {
        var rest: Substring?
        for prefix in ["- ", "* ", "• "] where line.hasPrefix(prefix) {
            rest = line.dropFirst(prefix.count)
            break
        }
        if rest == nil {
            // Numbered item: `1. Task` or `1) Task`
            var idx = line.startIndex
            while idx < line.endIndex, line[idx].isNumber {
                idx = line.index(after: idx)
            }
            if idx > line.startIndex, idx < line.endIndex, line[idx] == "." || line[idx] == ")" {
                let after = line.index(after: idx)
                if after < line.endIndex, line[after].isWhitespace {
                    rest = line[after...]
                }
            }
        }
        guard let rawBody = rest else { return nil }
        let trimmed = rawBody.trimmingCharacters(in: .whitespaces)
        // Skip category headers like `- Next steps:` or overly long prose paragraphs.
        guard !trimmed.hasSuffix(":"), trimmed.count >= 6, trimmed.count <= 220 else { return nil }
        return buildItem(from: trimmed, done: nil)
    }

    private static func buildItem(from raw: String, done: Bool?) -> ActionItem? {
        // Strip `[12:34]` / `[#1 12:34]` citations and markdown links to granipa-cite.
        var cleaned = raw
            .replacingOccurrences(
                of: #"\[([^\]]+)\]\(granipa-cite://[^)]+\)"#,
                with: "",
                options: .regularExpression)
            .replacingOccurrences(
                of: #"\[(?:#\d{1,2}\s*)?(?:\d{1,2}:)?\d{1,2}:\d{2}\]"#,
                with: "",
                options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var owner: String?
        // Leading `Owner: do X` or `Owner — do X`
        for sep in [": ", " — ", " - "] {
            if let range = cleaned.range(of: sep) {
                let candidate = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                let words = candidate.split(whereSeparator: \.isWhitespace)
                if !candidate.isEmpty,
                    candidate.count <= 26,
                    words.count <= 3,
                    !candidate.contains(where: \.isNumber),
                    !nonOwnerLabels.contains(candidate.lowercased())
                {
                    let remainder = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if remainder.count >= 6 {
                        owner = candidate
                        cleaned = remainder
                        break
                    }
                }
            }
        }

        // Trailing `do X (Owner)`
        if owner == nil, cleaned.hasSuffix(")"), let open = cleaned.lastIndex(of: "(") {
            let inside = String(cleaned[cleaned.index(after: open)..<cleaned.index(before: cleaned.endIndex)])
                .trimmingCharacters(in: .whitespaces)
            let words = inside.split(whereSeparator: \.isWhitespace)
            if !inside.isEmpty,
                inside.count <= 26,
                words.count <= 3,
                !inside.contains(where: \.isNumber),
                !nonOwnerLabels.contains(inside.lowercased())
            {
                let before = String(cleaned[..<open]).trimmingCharacters(in: .whitespaces)
                if before.count >= 6 {
                    owner = inside
                    cleaned = before
                }
            }
        }

        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " .;").union(.whitespacesAndNewlines))
        guard cleaned.count >= 5 else { return nil }
        return ActionItem(text: cleaned, owner: owner, done: done)
    }
}
