import Foundation

struct AskCitation: Equatable, Hashable, Sendable, Identifiable {
    let label: String
    let seconds: Double
    let meetingID: String?
    let meetingTitle: String?

    var id: String { "\(meetingID ?? "self")|\(Int(seconds.rounded()))|\(label)" }
}

struct AskExchange: Identifiable, Equatable, Sendable {
    let id: String
    let question: String
    var answer: String
    var citations: [AskCitation]
    var isStreaming: Bool
    var error: String?
}

/// Extracts `[MM:SS]` and `[H:MM:SS]` timestamp citations from LLM answers,
/// deduplicated in order of appearance.
enum CitationParser {
    private nonisolated(unsafe) static let timestampRegex =
        /\[(?:(?<h>\d{1,2}):)?(?<m>\d{1,2}):(?<s>\d{2})\]/

    static func extractTimestamps(from text: String, maxDuration: Double? = nil) -> [AskCitation] {
        var seen = Set<Int>()
        var citations: [AskCitation] = []
        for match in text.matches(of: timestampRegex) {
            let hours = match.output.h.flatMap { Int($0) } ?? 0
            guard let minutes = Int(match.output.m),
                let seconds = Int(match.output.s),
                seconds < 60,
                hours > 0 ? minutes < 60 : minutes < 600
            else { continue }
            let total = hours * 3600 + minutes * 60 + seconds
            if let maxDuration, maxDuration.isFinite, maxDuration > 0, Double(total) > maxDuration + 15 {
                continue
            }
            guard seen.insert(total).inserted else { continue }
            let label =
                hours > 0
                ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
                : String(format: "%d:%02d", minutes, seconds)
            citations.append(
                AskCitation(label: label, seconds: Double(total), meetingID: nil, meetingTitle: nil))
        }
        return citations
    }

    /// Extracts cross-meeting citations of the form `[#1 12:34]` or `[#1]`,
    /// mapped against the indexed meetings handed to the prompt.
    static func extractLibraryCitations(
        from text: String,
        meetings: [Meeting]
    ) -> [AskCitation] {
        let regex = /\[#(?<idx>\d{1,2})(?:\s+(?:(?<h>\d{1,2}):)?(?<m>\d{1,2}):(?<s>\d{2}))?\]/
        var seen = Set<String>()
        var results: [AskCitation] = []
        for match in text.matches(of: regex) {
            guard let index = Int(match.output.idx),
                index >= 1, index <= meetings.count
            else { continue }
            let meeting = meetings[index - 1]
            let secs: Int
            let stamp: String?
            if let mStr = match.output.m, let sStr = match.output.s,
                let m = Int(mStr), let s = Int(sStr), s < 60
            {
                let h = match.output.h.flatMap { Int($0) } ?? 0
                secs = h * 3600 + m * 60 + s
                stamp =
                    h > 0
                    ? String(format: "%d:%02d:%02d", h, m, s)
                    : String(format: "%d:%02d", m, s)
            } else {
                secs = 0
                stamp = nil
            }
            let key = "\(meeting.id)|\(secs)"
            guard seen.insert(key).inserted else { continue }
            let label = stamp.map { "\(meeting.title) · \($0)" } ?? meeting.title
            results.append(
                AskCitation(
                    label: label,
                    seconds: Double(secs),
                    meetingID: meeting.id,
                    meetingTitle: meeting.title))
        }
        return results
    }
}

enum MeetingAskService {
    private static let maxContextCharacters = 48_000

    static let starterQuestions: [String] = [
        "What were the key decisions?",
        "Any open risks or blockers?",
        "What are the main follow-ups?",
    ]

    static func buildMeetingPrompt(
        meeting: Meeting,
        segments: [TranscriptSegment],
        question: String,
        history: [AskExchange] = [],
        vocabulary: [String] = []
    ) -> String {
        let rawTranscript = EnhancementService.transcriptText(segments: segments)
        let boundedTranscript = truncateMiddle(rawTranscript, limit: maxContextCharacters)
        let notes = meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let vocabSection = Glossary.promptSection(terms: vocabulary)

        var historySection = ""
        let prior = history.filter { !$0.answer.isEmpty && $0.error == nil }.suffix(4)
        if !prior.isEmpty {
            let lines = prior.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            historySection = "\n## Previous Q&A in this session\n\(lines)\n"
        }

        return """
            You answer questions about a single recorded meeting using ONLY the evidence below.
            Rules:
            - Be concise, specific, and direct. No filler or pleasantries.
            - Cite exact timestamps in square brackets like [12:34] whenever referring to something said in the transcript.
            - If the meeting does not contain the answer, say so clearly in one sentence.
            - Reply in the same language as the user's question.
            - Output clean plain Markdown (short bullets when listing multiple items).
            \(vocabSection)
            ## Meeting
            Title: \(meeting.title)
            Date: \(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))
            \(summary.isEmpty ? "" : "\n## Summary\n\(summary)\n")
            \(notes.isEmpty ? "" : "\n## User's notes\n\(notes)\n")
            ## Transcript
            \(boundedTranscript.isEmpty ? "(no transcript available)" : boundedTranscript)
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
        vocabulary: [String] = []
    ) -> String {
        let vocabSection = Glossary.promptSection(terms: vocabulary)
        let perMeetingBudget = max(1_200, maxContextCharacters / max(1, meetings.count))
        var blocks: [String] = []
        for (offset, meeting) in meetings.enumerated() {
            let tag = "#\(offset + 1)"
            let date = meeting.createdAt.formatted(date: .abbreviated, time: .omitted)
            var body = ""
            if let summary = meeting.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
                !summary.isEmpty
            {
                body += "Summary: \(summary)\n"
            }
            if let enhanced = meeting.enhancedNotesMarkdown?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !enhanced.isEmpty
            {
                body += "Notes:\n\(enhanced)\n"
            } else {
                let raw = meeting.notesMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { body += "Notes:\n\(raw)\n" }
            }
            if let excerpt = excerptsByMeeting[meeting.id], !excerpt.isEmpty {
                body += "Transcript:\n\(excerpt)\n"
            }
            let clipped = String(body.prefix(perMeetingBudget))
            blocks.append("### [\(tag)] \(meeting.title) (\(date))\n\(clipped)")
        }

        return """
            You answer questions across a collection of recorded meetings ("\(scopeTitle)") using ONLY the evidence below.
            Rules:
            - Be concise, direct, and factual. Compare or synthesize across meetings when relevant.
            - Always cite sources using their bracket tag like [#1] or with timestamp [#1 12:34].
            - If the meetings don't cover the answer, say so plainly.
            - Reply in the same language as the user's question.
            \(vocabSection)
            ## Meetings
            \(blocks.joined(separator: "\n\n"))

            ## Question
            \(question)
            """
    }

    private static func truncateMiddle(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let headCount = Int(Double(limit) * 0.6)
        let tailCount = limit - headCount
        return "\(text.prefix(headCount))\n\n[… middle truncated for length …]\n\n\(text.suffix(tailCount))"
    }
}
