import Foundation

struct SpeakerSpan: Hashable, Sendable {
    /// nil: someone is speaking, but not anyone to name.
    let speakerID: String?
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
    /// voice changes. What no voice accounts for, or two share alike, keeps
    /// its label. Joined back together, the pieces of a line are its exact text.
    static func relabel(
        segments: [TranscriptSegment], spans: [SpeakerSpan],
        label: (String) -> String = { "Speaker \($0)" }
    ) -> [TranscriptSegment] {
        let timeline = SpanTimeline(spans)
        let labels = timeline.voices.map(label)
        guard !segments.isEmpty, !labels.isEmpty else { return segments }
        return segments.flatMap { segment -> [TranscriptSegment] in
            let overlap = timeline.overlap(from: segment.startSeconds, to: segment.endSeconds)
            let duration = max(segment.endSeconds - segment.startSeconds, 0.001)
            if labels.count == 1 {
                guard overlap.voices[0] >= duration * 0.2 else { return [segment] }
                guard overlap.nobody > 0 else { return [named(segment, labels[0])] }
            }
            if let words = segment.words, words.map(\.text).joined(separator: " ") == segment.text {
                return split(segment, words: words, timeline: timeline, labels: labels)
            }
            let heard = overlap.voices.reduce(overlap.nobody, +)
            guard let best = overlap.voices.indices.max(by: { overlap.voices[$0] < overlap.voices[$1] }),
                heard >= duration * 0.2, overlap.voices[best] >= heard * dominantShare
            else { return [segment] }
            return [named(segment, labels[best])]
        }
    }

    private static func named(_ segment: TranscriptSegment, _ label: String) -> TranscriptSegment {
        var copy = segment
        copy.speaker = label
        return copy
    }

    private static func split(
        _ segment: TranscriptSegment, words: [TranscriptWord], timeline: SpanTimeline, labels: [String]
    ) -> [TranscriptSegment] {
        let owners = owners(of: words, timeline: timeline)
        let starts = words.indices.filter { $0 == 0 || owners[$0] != owners[$0 - 1] }
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : words.count
            var piece = segment
            if let voice = owners[start] { piece.speaker = labels[voice] }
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

    /// The voice behind each word (nil: nobody to name), choosing the sequence
    /// that leaves the least speech unexplained with the fewest turns.
    private static func owners(of words: [TranscriptWord], timeline: SpanTimeline) -> [Int?] {
        // State 0 is nobody, so that a tie names no one; voice n is state n + 1.
        var costs = [Double](repeating: 0, count: timeline.voices.count + 1)
        var cameFrom: [[Int]] = []
        for (index, word) in words.enumerated() {
            let duration = max(word.end - word.start, 0.05)
            var overlap = timeline.overlap(from: word.start, to: word.start + duration)
            // With one person on the call, what nobody else said is theirs.
            if overlap.voices.count == 1 {
                overlap.voices[0] = max(overlap.voices[0], duration - overlap.nobody)
            }
            let turn = index == 0 || endsSentence(words[index - 1], before: word) ? turnCost : midSentenceTurnCost
            let cheapest = cheapestState(costs)
            var next = costs
            var origin = Array(costs.indices)
            for state in costs.indices {
                if costs[cheapest] + turn < costs[state] {
                    next[state] = costs[cheapest] + turn
                    origin[state] = cheapest
                }
                next[state] += duration - (state == 0
                    ? max(duration / 2, overlap.nobodyAlone)
                    : overlap.alone(state - 1))
            }
            costs = next
            cameFrom.append(origin)
        }
        var owners = [Int?](repeating: nil, count: words.count)
        var state = cheapestState(costs)
        for index in words.indices.reversed() {
            owners[index] = state == 0 ? nil : state - 1
            state = cameFrom[index][state]
        }
        return owners
    }

    /// The first state wins unless another is clearly cheaper than rounding.
    private static func cheapestState(_ costs: [Double]) -> Int {
        let best = costs.indices.dropFirst().min { costs[$0] < costs[$1] } ?? 0
        return costs[best] < costs[0] - 1e-6 ? best : 0
    }

    private static func endsSentence(_ word: TranscriptWord, before next: TranscriptWord) -> Bool {
        next.start - word.end >= pauseSeconds || word.text.last.map { ".?!…".contains($0) } ?? false
    }

    /// Seconds each voice, and those who are nobody to name, speak within an
    /// interval.
    private struct Overlap {
        var voices: [Double]
        var nobody: Double

        /// What a voice says beyond whoever talks over it the most: when two
        /// speak alike, neither accounts for the words.
        func alone(_ voice: Int) -> Double {
            let others = voices.indices.reduce(nobody) { $1 == voice ? $0 : max($0, voices[$1]) }
            return max(0, voices[voice] - others)
        }

        var nobodyAlone: Double { max(0, nobody - (voices.max() ?? 0)) }
    }

    private struct SpanTimeline {
        let voices: [String]
        private let spans: [(voice: Int?, start: Double, end: Double)]
        /// Latest end among the spans up to each one, so that a long call is
        /// not scanned whole for every word.
        private let latestEnds: [Double]

        init(_ spans: [SpeakerSpan]) {
            let valid = spans.filter { $0.end > $0.start }
            let voices = Set(valid.compactMap(\.speakerID)).sorted()
            let indexes = Dictionary(uniqueKeysWithValues: voices.enumerated().map { ($1, $0) })
            self.voices = voices
            self.spans = valid
                .map { (voice: $0.speakerID.flatMap { indexes[$0] }, start: $0.start, end: $0.end) }
                .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            var latest = -Double.infinity
            latestEnds = self.spans.map {
                latest = max(latest, $0.end)
                return latest
            }
        }

        func overlap(from start: Double, to end: Double) -> Overlap {
            var result = Overlap(voices: [Double](repeating: 0, count: voices.count), nobody: 0)
            var index = latestEnds.firstSortedIndex { $0 > start }
            while index < spans.count, spans[index].start < end {
                let span = spans[index]
                let seconds = max(0, min(end, span.end) - max(start, span.start))
                if let voice = span.voice {
                    result.voices[voice] = min(result.voices[voice] + seconds, end - start)
                } else {
                    result.nobody = min(result.nobody + seconds, end - start)
                }
                index += 1
            }
            return result
        }
    }

    // MARK: - Names a transcript had before it was made again

    /// Whether someone chose this label, rather than the app for want of a name.
    static func isName(_ label: String) -> Bool {
        label != "Me" && label != "Them" && !label.hasPrefix("Speaker ")
    }

    /// Who the voices in `segments` were in `previous`, the lines these ones
    /// replace. A name goes with one voice: the one that speaks most where it
    /// was, if that voice speaks less under any other name.
    static func voiceNames(
        from previous: [TranscriptSegment], for segments: [TranscriptSegment]
    ) -> [String: String] {
        let timeline = SpanTimeline(spans(of: previous, naming: names(in: previous)))
        var shared: [String: [Double]] = [:]
        for segment in segments where segment.speaker.hasPrefix("Speaker ") {
            let overlap = timeline.overlap(from: segment.startSeconds, to: segment.endSeconds).voices
            let sum = shared[segment.speaker] ?? [Double](repeating: 0, count: overlap.count)
            shared[segment.speaker] = zip(sum, overlap).map(+)
        }
        var result: [String: String] = [:]
        for (voice, seconds) in shared {
            guard let name = seconds.indices.max(by: { seconds[$0] < seconds[$1] }), seconds[name] > 0,
                shared.allSatisfy({ $0.key == voice || $0.value[name] < seconds[name] })
            else { continue }
            result[voice] = timeline.voices[name]
        }
        return result
    }

    /// Carries the names of `previous` over to the lines that replace it: with
    /// their voice, or on the words they were on when none took them.
    static func keepingNames(
        of previous: [TranscriptSegment], in segments: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        let voices = voiceNames(from: previous, for: segments)
        return relabel(
            segments: applyNames(voices, to: segments),
            spans: spans(of: previous, naming: names(in: previous).subtracting(voices.values)),
            label: { $0 })
    }

    private static func names(in segments: [TranscriptSegment]) -> Set<String> {
        Set(segments.map(\.speaker).filter(isName))
    }

    private static func spans(of segments: [TranscriptSegment], naming names: Set<String>) -> [SpeakerSpan] {
        segments.map {
            SpeakerSpan(
                speakerID: names.contains($0.speaker) ? $0.speaker : nil,
                start: $0.startSeconds, end: $0.endSeconds)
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
