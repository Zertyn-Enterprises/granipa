import Foundation

struct SpeakerSpan: Hashable, Sendable {
    let speakerID: String
    let start: Double
    let end: Double
}

enum SpeakerMapping {
    static func relabel(segments: [TranscriptSegment], spans: [SpeakerSpan]) -> [TranscriptSegment] {
        guard !segments.isEmpty, !spans.isEmpty else { return segments }
        // Two-pointer sweep over sorted spans in O(S log S + P log P + S + P)
        // with deterministic tie-breaking by ascending speakerID.
        let sortedSpans = spans
            .filter { $0.end > $0.start }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.end < rhs.end
            }
        guard !sortedSpans.isEmpty else { return segments }

        var maxEndPrefix = [Double](repeating: 0, count: sortedSpans.count)
        var runningMax = -Double.infinity
        for i in sortedSpans.indices {
            runningMax = max(runningMax, sortedSpans[i].end)
            maxEndPrefix[i] = runningMax
        }

        let order = segments.indices.sorted {
            segments[$0].startSeconds < segments[$1].startSeconds
        }
        var result = segments
        var left = 0
        var overlaps: [String: Double] = [:]
        overlaps.reserveCapacity(4)

        for segIndex in order {
            let segment = segments[segIndex]
            let segStart = segment.startSeconds
            let segEnd = segment.endSeconds
            while left < sortedSpans.count && maxEndPrefix[left] <= segStart {
                left += 1
            }
            overlaps.removeAll(keepingCapacity: true)
            var idx = left
            while idx < sortedSpans.count {
                let span = sortedSpans[idx]
                if span.start >= segEnd { break }
                let overlap = min(segEnd, span.end) - max(segStart, span.start)
                if overlap > 0 {
                    overlaps[span.speakerID, default: 0] += overlap
                }
                idx += 1
            }
            let duration = max(segEnd - segStart, 0.001)
            guard
                let best = overlaps.max(by: { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value < rhs.value }
                    return lhs.key > rhs.key
                }),
                best.value >= duration * 0.2
            else {
                continue
            }
            result[segIndex].speaker = "Speaker \(best.key)"
        }
        return result
    }

    static func nameInferencePrompt(transcript: String, speakerLabels: [String]) -> String {
        """
        Below is a meeting transcript. "Me" is the user. Speakers labeled \
        \(speakerLabels.joined(separator: ", ")) are remote participants whose real names \
        are unknown. Infer their names from context: introductions, greetings, people \
        addressing each other by name.

        Respond with ONLY a JSON object mapping each speaker label to a real name or null. \
        Use a name only when you are confident; otherwise use null. Example: \
        {"Speaker 1": "Maria", "Speaker 2": null}

        ## Transcript
        \(transcript)
        """
    }

    static func parseNames(_ raw: String, speakerLabels: [String]) -> [String: String] {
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
        return names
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
