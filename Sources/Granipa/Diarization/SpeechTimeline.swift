import Foundation

#if canImport(FluidAudio)
import FluidAudio
#endif

/// The stretches of a recording that hold transcribed words, laid end to end.
///
/// Call audio is near-digital silence between turns. The diarizer normalizes
/// each 10 s window as a whole, so the share of silence in it shifts the voice
/// embedding: one person came out as two voices, and two people as one.
/// Hearing only the words keeps every window full of speech.
struct SpeechTimeline: Sendable {
    /// Kept around each word: recognizer timings are not sample-accurate.
    static let padding = 0.15

    /// Ascending, disjoint spans of the recording, in meeting seconds.
    let ranges: [Range<Double>]
    /// Where each range starts once they are laid end to end.
    private let offsets: [Double]
    let duration: Double

    init(segments: [TranscriptSegment], recordingDuration: Double) {
        let spoken = segments.flatMap { segment -> [(start: Double, end: Double)] in
            if let words = segment.words, !words.isEmpty {
                return words.map { ($0.start, $0.end) }
            }
            return [(segment.startSeconds, segment.endSeconds)]
        }
        .filter { $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }
        .map { (start: max(0, $0.start - Self.padding), end: min(recordingDuration, $0.end + Self.padding)) }
        .filter { $0.end > $0.start }
        .sorted { $0.start < $1.start }

        var merged: [Range<Double>] = []
        for piece in spoken {
            if let last = merged.last, piece.start <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, piece.end)
            } else {
                merged.append(piece.start..<piece.end)
            }
        }
        var total = 0.0
        offsets = merged.map { range in
            defer { total += range.upperBound - range.lowerBound }
            return total
        }
        ranges = merged
        duration = total
    }

    /// Meeting time of a moment of the joined speech. Where two ranges meet,
    /// `opening` picks the start of the later one and a closing edge the end
    /// of the earlier one, so a span never swallows the gap around it.
    func meetingTime(at seconds: Double, opening: Bool) -> Double {
        guard let last = ranges.indices.last else { return seconds }
        let after = offsets.firstSortedIndex { opening ? $0 > seconds : $0 >= seconds }
        let index = min(max(after - 1, 0), last)
        return min(ranges[index].lowerBound + max(0, seconds - offsets[index]), ranges[index].upperBound)
    }
}

extension Array {
    /// First index whose element satisfies `predicate`, in an array where all
    /// those that do come last.
    func firstSortedIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if predicate(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

#if canImport(FluidAudio)
/// Feeds the diarizer the joined speech straight from the recording's samples.
struct SpeechSampleSource: AudioSampleSource {
    private let recording: any AudioSampleSource
    private let ranges: [Range<Int>]
    private let offsets: [Int]
    let sampleCount: Int

    init(recording: any AudioSampleSource, timeline: SpeechTimeline, sampleRate: Int) {
        self.recording = recording
        var total = 0
        var ranges: [Range<Int>] = []
        var offsets: [Int] = []
        for range in timeline.ranges {
            let start = min(Int(range.lowerBound * Double(sampleRate)), recording.sampleCount)
            let end = min(Int(range.upperBound * Double(sampleRate)), recording.sampleCount)
            guard end > start else { continue }
            ranges.append(start..<end)
            offsets.append(total)
            total += end - start
        }
        self.ranges = ranges
        self.offsets = offsets
        sampleCount = total
    }

    func copySamples(
        into destination: UnsafeMutablePointer<Float>, offset: Int, count: Int
    ) throws {
        var index = max(offsets.firstSortedIndex { $0 > offset } - 1, 0)
        var copied = 0
        while copied < count, index < ranges.count {
            let skipped = offset + copied - offsets[index]
            let length = min(ranges[index].count - skipped, count - copied)
            if length > 0 {
                try recording.copySamples(
                    into: destination.advanced(by: copied),
                    offset: ranges[index].lowerBound + skipped, count: length)
                copied += length
            }
            index += 1
        }
        if copied < count {
            destination.advanced(by: copied).update(repeating: 0, count: count - copied)
        }
    }
}
#endif
