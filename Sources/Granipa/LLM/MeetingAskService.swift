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
    private static let fastContextCharacters = 14_000
    private static let thoroughContextCharacters = 36_000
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

    static func buildMeetingPrompt(
        meeting: Meeting,
        segments: [TranscriptSegment],
        question: String,
        history: [AskExchange] = [],
        vocabulary: [String] = [],
        fast: Bool = true
    ) -> String {
        let limit = fast ? fastContextCharacters : thoroughContextCharacters
        let boundedTranscript = selectRelevantTranscript(
            segments: segments, question: question, limit: limit)
        let notes = meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let enhanced = (fast ? meeting.enhancedNotesMarkdown : nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let vocabSection = Glossary.promptSection(terms: vocabulary)

        var historySection = ""
        let prior = history.filter { !$0.answer.isEmpty && $0.error == nil }.suffix(3)
        if !prior.isEmpty {
            let lines = prior.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            historySection = "\n## Previous Q&A\n\(lines)\n"
        }

        return """
            Answer using ONLY this meeting's evidence.
            Rules: concise, direct, no filler. Cite transcript timestamps as [12:34]. Reply in the question's language. Plain Markdown bullets when listing. If absent, say so in one sentence.
            \(vocabSection)
            ## Meeting
            Title: \(meeting.title) · Date: \(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))
            \(summary.isEmpty ? "" : "\n## Summary\n\(summary)\n")
            \(enhanced.isEmpty ? "" : "\n## AI Notes\n\(String(enhanced.prefix(2_400)))\n")
            \(notes.isEmpty ? "" : "\n## User notes\n\(String(notes.prefix(2_000)))\n")
            ## Transcript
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
        fast: Bool = true
    ) -> String {
        let vocabSection = Glossary.promptSection(terms: vocabulary)
        let totalBudget = fast ? fastContextCharacters : thoroughContextCharacters
        let perMeetingBudget = max(900, totalBudget / max(1, meetings.count))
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
            if let excerpt = excerptsByMeeting[meeting.id], !excerpt.isEmpty {
                body += "Excerpts:\n\(excerpt)\n"
            }
            blocks.append("### [#\(offset + 1)] \(meeting.title) (\(date))\n\(String(body.prefix(perMeetingBudget)))")
        }

        return """
            Answer across meetings in "\(scopeTitle)" using ONLY the evidence below.
            Rules: concise, direct, factual. Always cite sources as [#1] or [#1 12:34]. Reply in the question's language. Plain Markdown. If absent, say so plainly.
            \(vocabSection)
            ## Meetings
            \(blocks.joined(separator: "\n\n"))

            ## Question
            \(question)
            """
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
