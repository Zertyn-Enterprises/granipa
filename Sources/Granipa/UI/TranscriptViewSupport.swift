import SwiftUI

/// Filtered rows and speaker names, recomputed only when the transcript,
/// query or speaker filter change. Array equality short-circuits on shared
/// storage, so recognising an unchanged transcript is cheap.
@MainActor
final class TranscriptRowsCache {
    private var inputs: (segments: [TranscriptSegment], query: String, speaker: String?)?
    private var rows: [TranscriptSegment] = []
    private var speakers: [String] = []

    func rows(for segments: [TranscriptSegment], query: String, speaker: String?)
        -> (rows: [TranscriptSegment], speakers: [String])
    {
        if let inputs, inputs.query == query, inputs.speaker == speaker,
            inputs.segments == segments
        {
            return (rows, speakers)
        }
        inputs = (segments, query, speaker)
        rows = TranscriptQuery.filter(segments: segments, query: query, speaker: speaker)
        speakers = TranscriptQuery.speakers(in: segments)
        return (rows, speakers)
    }
}

/// The only reader of the playback clock in the transcript: the list
/// re-renders when the current line changes, not on every 50 ms tick.
struct TranscriptPlaybackCursor: View {
    let playback: MeetingPlaybackController
    let rows: [TranscriptSegment]
    @Binding var currentIDs: Set<String>

    var body: some View {
        let ids = Set(TranscriptQuery.containing(rows, at: playback.currentTime).map(\.id))
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: ids, initial: true) { currentIDs = ids }
            .accessibilityHidden(true)
    }
}

/// A click on a line from the other channel switches the player to that
/// channel first; play() is ignored while the file prepares, so the seek
/// (and play) wait for the new file to load.
struct TranscriptPendingStart: Equatable {
    let seconds: Double
    let play: Bool
}

struct TranscriptDisplayRow: Identifiable, Equatable, Sendable {
    let segment: TranscriptSegment
    /// True when the immediately preceding visible segment shares the same
    /// speaker and channel within the turn-grouping gap.
    let isContinuation: Bool

    var id: String { segment.id }
}

/// Visually merges consecutive lines from the same speaker so dialogue reads
/// cleanly without repeating the speaker header on every short utterance.
enum TranscriptGrouping {
    static let defaultMaxGapSeconds: Double = 45

    static func group(
        _ segments: [TranscriptSegment],
        maxGapSeconds: Double = defaultMaxGapSeconds
    ) -> [TranscriptDisplayRow] {
        var result: [TranscriptDisplayRow] = []
        result.reserveCapacity(segments.count)
        var previous: TranscriptSegment?
        for segment in segments {
            let continuation: Bool
            if let prev = previous,
                prev.speaker == segment.speaker,
                prev.channel == segment.channel
            {
                let gap = segment.startSeconds - prev.endSeconds
                continuation = gap.isFinite && gap <= maxGapSeconds && gap >= -5
            } else {
                continuation = false
            }
            result.append(TranscriptDisplayRow(segment: segment, isContinuation: continuation))
            previous = segment
        }
        return result
    }
}

/// Request from global search or Ask to jump straight to a specific transcript
/// segment or timestamp inside `MeetingDetailView`.
struct TranscriptJump: Equatable, Sendable {
    let meetingID: String
    let segmentID: String?
    let seconds: Double?
    let highlightQuery: String?
}
