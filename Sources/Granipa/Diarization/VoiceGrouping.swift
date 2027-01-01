import Foundation

/// What the diarizer heard in one window from one of its clusters.
struct VoiceSample: Sendable {
    let cluster: String
    let start: Double
    let end: Double
    let embedding: [Float]
}

struct Voice: Sendable {
    /// A number, in the order they first speak; nil for voices heard too
    /// little to be anyone.
    let id: String?
    let embedding: [Float]
    let spans: [SpeakerSpan]
}

/// Turns the diarizer's clusters into people. The diarizer is asked to split
/// finely: a voice split in two can be joined here, two people it put in one
/// cluster cannot be told apart afterwards.
enum VoiceGrouping {
    /// Clusters of one person measured 0.71–0.98 on real calls; those of two
    /// people, at most 0.57.
    static let sameVoiceSimilarity: Float = 0.65
    /// A voice heard for less than this (a video someone plays, one "hello")
    /// is nobody, and what it says stays unnamed.
    static let minimumSpeechSeconds = 12.0

    /// `spans` and `samples` share the same clock and cluster IDs.
    static func voices(
        spans: [SpeakerSpan], samples: [VoiceSample], firstNumber: Int = 1
    ) -> [Voice] {
        var groups = Dictionary(grouping: samples, by: \.cluster)
            .sorted { $0.key < $1.key }
            .compactMap { cluster, samples -> Group? in
                let vectors = samples.map { VoiceprintMath.normalized($0.embedding) }.filter { !$0.isEmpty }
                guard var sum = vectors.first else { return nil }
                for vector in vectors.dropFirst() where vector.count == sum.count {
                    for index in sum.indices { sum[index] += vector[index] }
                }
                return Group(clusters: [cluster], sum: sum)
            }
        while let pair = closestPair(in: groups), pair.similarity >= sameVoiceSimilarity {
            let absorbed = groups.remove(at: pair.second)
            groups[pair.first].clusters.formUnion(absorbed.clusters)
            for index in absorbed.sum.indices { groups[pair.first].sum[index] += absorbed.sum[index] }
        }

        let heard = groups.compactMap { group -> (embedding: [Float], spans: [Range<Double>])? in
            // The diarizer gives speech too short to recognize to its first
            // cluster; only speech it compared with a voice counts.
            let compared = union(samples.filter { group.clusters.contains($0.cluster) }.map { ($0.start, $0.end) })
            let spoken = union(spans.filter { $0.speakerID.map(group.clusters.contains) ?? false }.map { ($0.start, $0.end) })
            let spans = intersection(spoken, compared)
            return spans.isEmpty ? nil : (VoiceprintMath.normalized(group.sum), spans)
        }
        func speech(_ spans: [Range<Double>]) -> Double {
            spans.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        }
        // A short call may hold no voice that long: its main one still counts.
        let longest = heard.map { speech($0.spans) }.max() ?? 0
        var number = firstNumber
        return heard
            .sorted { $0.spans[0].lowerBound < $1.spans[0].lowerBound }
            .map { voice in
                var id: String?
                if speech(voice.spans) >= min(minimumSpeechSeconds, longest) {
                    id = "\(number)"
                    number += 1
                }
                return Voice(
                    id: id, embedding: voice.embedding,
                    spans: voice.spans.map {
                        SpeakerSpan(speakerID: id, start: $0.lowerBound, end: $0.upperBound)
                    })
            }
    }

    private struct Group {
        var clusters: Set<String>
        var sum: [Float]
    }

    private static func closestPair(in groups: [Group]) -> (first: Int, second: Int, similarity: Float)? {
        var best: (first: Int, second: Int, similarity: Float)?
        for first in groups.indices {
            for second in groups.indices where second > first {
                let similarity = VoiceprintMath.cosineSimilarity(groups[first].sum, groups[second].sum)
                if similarity > best?.similarity ?? -.infinity { best = (first, second, similarity) }
            }
        }
        return best
    }

    private static func union(_ spans: [(start: Double, end: Double)]) -> [Range<Double>] {
        var merged: [Range<Double>] = []
        for span in spans.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, span.start <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, span.end)
            } else {
                merged.append(span.start..<span.end)
            }
        }
        return merged
    }

    private static func intersection(_ lhs: [Range<Double>], _ rhs: [Range<Double>]) -> [Range<Double>] {
        var result: [Range<Double>] = []
        var left = 0
        var right = 0
        while left < lhs.count, right < rhs.count {
            let start = max(lhs[left].lowerBound, rhs[right].lowerBound)
            let end = min(lhs[left].upperBound, rhs[right].upperBound)
            if end > start { result.append(start..<end) }
            if lhs[left].upperBound < rhs[right].upperBound { left += 1 } else { right += 1 }
        }
        return result
    }
}
