import Foundation

struct SpeakerSpan: Hashable, Sendable {
    let speakerID: String
    let start: Double
    let end: Double
}

enum SpeakerMapping {
    /// Seconds of contrary evidence it takes to change speaker. Between
    /// sentences turns are expected; inside one, a word or two that seem to be
    /// someone else's are more likely a timing error.
    static let turnCost = 0.15
    static let midSentenceTurnCost = 0.6
    /// A silence this long between two words ends the sentence too.
    static let pauseSeconds = 0.5
    /// Without word timings a line cannot be split, so it is named only when
    /// one voice holds at least this much of what was heard in it.
    static let dominantShare = 0.6

    /// Names each line after whoever speaks in it, splitting it where the
    /// voice changes. What no voice accounts for keeps its label. Joined back
    /// together, the pieces of a line are its exact text.
    static func relabel(segments: [TranscriptSegment], spans: [SpeakerSpan]) -> [TranscriptSegment] {
        let timeline = SpanTimeline(spans)
        guard !segments.isEmpty, let onlyVoice = timeline.voices.first else { return segments }
        return segments.flatMap { segment -> [TranscriptSegment] in
            let overlaps = timeline.overlaps(from: segment.startSeconds, to: segment.endSeconds)
            guard timeline.voices.count > 1 else {
                let duration = max(segment.endSeconds - segment.startSeconds, 0.001)
                guard overlaps[0] >= duration * 0.2 else { return [segment] }
                return [named(segment, onlyVoice)]
            }
            if let words = segment.words, words.map(\.text).joined(separator: " ") == segment.text {
                return split(segment, words: words, timeline: timeline)
            }
            let heard = overlaps.reduce(0, +)
            guard let best = overlaps.indices.max(by: { overlaps[$0] < overlaps[$1] }),
                heard >= (segment.endSeconds - segment.startSeconds) * 0.2,
                overlaps[best] >= heard * dominantShare, heard > 0
            else { return [segment] }
            return [named(segment, timeline.voices[best])]
        }
    }

    private static func named(_ segment: TranscriptSegment, _ voice: String) -> TranscriptSegment {
        var copy = segment
        copy.speaker = "Speaker \(voice)"
        return copy
    }

    private static func split(
        _ segment: TranscriptSegment, words: [TranscriptWord], timeline: SpanTimeline
    ) -> [TranscriptSegment] {
        let owners = owners(of: words, timeline: timeline)
        let starts = words.indices.filter { $0 == 0 || owners[$0] != owners[$0 - 1] }
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : words.count
            var piece = segment
            if let voice = owners[start] { piece.speaker = "Speaker \(timeline.voices[voice])" }
            guard starts.count > 1 else { return piece }
            if index > 0 {
                piece.id = UUID().uuidString
                piece.startSeconds = words[start].start
            }
            if end < words.count { piece.endSeconds = words[end - 1].end }
            piece.words = Array(words[start..<end])
            piece.text = words[start..<end].map(\.text).joined(separator: " ")
            return piece
        }
    }

    /// The voice behind each word (nil: nobody known), choosing the sequence
    /// that leaves the least speech unexplained with the fewest turns.
    private static func owners(of words: [TranscriptWord], timeline: SpanTimeline) -> [Int?] {
        let unknown = timeline.voices.count
        var costs = [Double](repeating: 0, count: unknown + 1)
        var cameFrom: [[Int]] = []
        for (index, word) in words.enumerated() {
            let duration = max(word.end - word.start, 0.05)
            let overlaps = timeline.overlaps(from: word.start, to: word.start + duration)
            let turn = index == 0 || endsSentence(words[index - 1], before: word) ? turnCost : midSentenceTurnCost
            let cheapest = costs.indices.min { costs[$0] < costs[$1] } ?? unknown
            var next = costs
            var origin = Array(costs.indices)
            for state in costs.indices {
                if costs[cheapest] + turn < costs[state] {
                    next[state] = costs[cheapest] + turn
                    origin[state] = cheapest
                }
                next[state] += state == unknown ? duration / 2 : duration - min(overlaps[state], duration)
            }
            costs = next
            cameFrom.append(origin)
        }
        var owners = [Int?](repeating: nil, count: words.count)
        var state = costs.indices.min { costs[$0] < costs[$1] } ?? unknown
        for index in words.indices.reversed() {
            owners[index] = state == unknown ? nil : state
            state = cameFrom[index][state]
        }
        return owners
    }

    private static func endsSentence(_ word: TranscriptWord, before next: TranscriptWord) -> Bool {
        next.start - word.end >= pauseSeconds || word.text.last.map { ".?!…".contains($0) } ?? false
    }

    /// Seconds each voice speaks within an interval, without scanning every
    /// span of a long call.
    private struct SpanTimeline {
        let voices: [String]
        private let spans: [(voice: Int, start: Double, end: Double)]
        /// Latest end among the spans up to each one.
        private let latestEnds: [Double]

        init(_ spans: [SpeakerSpan]) {
            let valid = spans.filter { $0.end > $0.start }
            let voices = Set(valid.map(\.speakerID)).sorted()
            let indexes = Dictionary(uniqueKeysWithValues: voices.enumerated().map { ($1, $0) })
            self.voices = voices
            self.spans = valid
                .map { (voice: indexes[$0.speakerID] ?? 0, start: $0.start, end: $0.end) }
                .sorted { ($0.start, $0.end, $0.voice) < ($1.start, $1.end, $1.voice) }
            var latest = -Double.infinity
            latestEnds = self.spans.map {
                latest = max(latest, $0.end)
                return latest
            }
        }

        func overlaps(from start: Double, to end: Double) -> [Double] {
            var result = [Double](repeating: 0, count: voices.count)
            var index = latestEnds.firstSortedIndex { $0 > start }
            while index < spans.count, spans[index].start < end {
                let span = spans[index]
                result[span.voice] += max(0, min(end, span.end) - max(start, span.start))
                index += 1
            }
            return result
        }
    }

    static func nameInferencePrompt(transcript: String, speakerLabels: [String]) -> String {
        """
        Below is a meeting transcript. "Me" is the user. Speakers labeled \
        \(speakerLabels.joined(separator: ", ")) are remote participants whose real names \
        are unknown. "Them" is a remote participant who could not be told apart. Infer \
        their names from context: introductions, greetings, people addressing each other \
        by name. A name someone says usually belongs to the person they are talking to, \
        not to them.

        Respond with ONLY a JSON object mapping each speaker label to a real name or null. \
        Use a name only when you are confident; otherwise use null. Example: \
        {"Speaker 1": "Maria", "Speaker 2": null}

        ## Transcript
        \(transcript)
        """
    }

    /// Two voices are two people: a name given to both, or one already `taken`
    /// by another voice, is a guess and names neither.
    static func parseNames(
        _ raw: String, speakerLabels: [String], taken: Set<String> = []
    ) -> [String: String] {
        guard
            let start = raw.firstIndex(of: "{"),
            let end = raw.lastIndex(of: "}"),
            start < end,
            let decoded = try? JSONDecoder().decode(
                [String: String?].self, from: Data(String(raw[start...end]).utf8))
        else {
            return [:]
        }
        var names: [String: String] = [:]
        for label in speakerLabels {
            guard
                let value = decoded[label] ?? nil,
                case let name = value.trimmingCharacters(in: .whitespacesAndNewlines),
                !name.isEmpty,
                name.count <= 40,
                !["null", "unknown", "n/a", "desconocido"].contains(name.lowercased())
            else { continue }
            names[label] = name
        }
        let uses = Dictionary(grouping: names.values) { $0.lowercased() }
        let unavailable = Set(taken.map { $0.lowercased() })
        return names.filter { uses[$0.value.lowercased()]?.count == 1 && !unavailable.contains($0.value.lowercased()) }
    }

    static func applyNames(_ names: [String: String], to segments: [TranscriptSegment]) -> [TranscriptSegment] {
        guard !names.isEmpty else { return segments }
        return segments.map { segment in
            guard let name = names[segment.speaker] else { return segment }
            var copy = segment
            copy.speaker = name
            return copy
        }
    }
}
