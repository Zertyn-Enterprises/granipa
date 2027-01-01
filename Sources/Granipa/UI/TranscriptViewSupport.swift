import SwiftUI

/// Filtered rows and speaker names, recomputed only when the transcript,
/// query or speaker filter change. Array equality short-circuits on shared
/// storage, so recognising an unchanged transcript is cheap.
@MainActor
final class TranscriptRowsCache {
    private var inputs: (segments: [TranscriptSegment], query: String, speaker: String?)?
    private var timeline = TranscriptTimeline([])
    private var grouped: [TranscriptDisplayRow] = []
    private var speakers: [String] = []

    func rows(for segments: [TranscriptSegment], query: String, speaker: String?)
        -> (timeline: TranscriptTimeline, grouped: [TranscriptDisplayRow], speakers: [String])
    {
        if let inputs, inputs.query == query, inputs.speaker == speaker,
            inputs.segments == segments
        {
            return (timeline, grouped, speakers)
        }
        inputs = (segments, query, speaker)
        let rows = TranscriptQuery.filter(segments: segments, query: query, speaker: speaker)
        timeline = TranscriptTimeline(rows)
        grouped = TranscriptGrouping.group(
            rows, unnamedApart: SpeakerRename.hasVoicesApart(segments))
        speakers = TranscriptQuery.speakers(in: segments)
        return (timeline, grouped, speakers)
    }
}

/// The only reader of the playback clock in the transcript: the list
/// re-renders when the current line changes, not on every 50 ms tick.
struct TranscriptPlaybackCursor: View {
    let playback: MeetingPlaybackController
    let timeline: TranscriptTimeline
    @Binding var currentIDs: Set<String>

    var body: some View {
        let ids = Set(timeline.containing(at: playback.currentTime).map(\.id))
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
/// With `unnamedApart`, lines without a name may be different people's: each
/// keeps its header, which is also where it is named.
enum TranscriptGrouping {
    static let defaultMaxGapSeconds: Double = 45

    static func group(
        _ segments: [TranscriptSegment],
        unnamedApart: Bool = false,
        maxGapSeconds: Double = defaultMaxGapSeconds
    ) -> [TranscriptDisplayRow] {
        var result: [TranscriptDisplayRow] = []
        result.reserveCapacity(segments.count)
        var previous: TranscriptSegment?
        for segment in segments {
            let continuation: Bool
            if let prev = previous,
                prev.speaker == segment.speaker,
                prev.channel == segment.channel,
                !(unnamedApart && segment.speaker == DiarizationService.unnamedSpeaker)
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

/// Maps stored per-word audio timings (`[TranscriptWord]`) onto `TranscriptSegment.text`
/// character ranges without altering punctuation, casing, or spacing, enabling
/// live word-by-word playback highlighting and 1-click word seeking.
enum TranscriptWordLayout {
    static let wordSeekScheme = "granipa-word"

    struct MappedWord: Equatable, Sendable {
        let range: Range<String.Index>
        let word: TranscriptWord
        let index: Int
    }

    static func seekURL(seconds: Double) -> URL? {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        return URL(string: String(format: "%@://seek/%.3f", wordSeekScheme, clamped))
    }

    static func parseSeekSeconds(_ url: URL) -> Double? {
        guard url.scheme == wordSeekScheme, url.host == "seek" else { return nil }
        let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let value = Double(raw), value.isFinite, value >= 0 else { return nil }
        return value
    }

    static func mapWords(_ words: [TranscriptWord], in text: String) -> [MappedWord] {
        guard !words.isEmpty, !text.isEmpty else { return [] }
        var mapped: [MappedWord] = []
        mapped.reserveCapacity(words.count)
        var cursor = text.startIndex

        for (index, word) in words.enumerated() {
            var scanStart = cursor
            while scanStart < text.endIndex, text[scanStart].isWhitespace {
                scanStart = text.index(after: scanStart)
            }
            guard scanStart < text.endIndex else { break }

            let token = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }

            let maxLookahead = text.index(scanStart, offsetBy: 36, limitedBy: text.endIndex) ?? text.endIndex
            let window = scanStart..<maxLookahead

            if let exact = text.range(
                of: token,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: window)
            {
                mapped.append(MappedWord(range: exact, word: word, index: index))
                cursor = exact.upperBound
                continue
            }

            let core = alphanumericCore(of: token)
            if !core.isEmpty,
                let coreRange = text.range(
                    of: core,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: window)
            {
                var lower = coreRange.lowerBound
                while lower > scanStart, !text[text.index(before: lower)].isWhitespace {
                    lower = text.index(before: lower)
                }
                var upper = coreRange.upperBound
                while upper < text.endIndex, !text[upper].isWhitespace {
                    upper = text.index(after: upper)
                }
                let expanded = lower..<upper
                mapped.append(MappedWord(range: expanded, word: word, index: index))
                cursor = expanded.upperBound
            }
        }
        return mapped
    }

    static func activeWordIndex(in words: [TranscriptWord], at time: Double) -> Int? {
        guard !words.isEmpty, time.isFinite,
            let first = words.first, let last = words.last
        else { return nil }
        let tailEnd = max(last.end, last.start + 0.08)
        guard time >= first.start - 0.08, time <= tailEnd + 0.35 else { return nil }

        var directMatch: Int?
        for (idx, word) in words.enumerated() {
            let end = max(word.end, word.start + 0.05)
            if time >= word.start - 0.03 && time <= end + 0.04 {
                directMatch = idx
            }
        }
        if let directMatch { return directMatch }

        // Bridge short natural speech micro-gaps (<= 350ms) so cadence highlights smoothly without flicker.
        for idx in 0..<(words.count - 1) {
            let end = max(words[idx].end, words[idx].start)
            let nextStart = words[idx + 1].start
            if time > end && time < nextStart && (nextStart - end) <= 0.35 {
                return idx
            }
        }
        if time > tailEnd && time <= tailEnd + 0.20 {
            return words.count - 1
        }
        return nil
    }

    static func renderText(
        text: String,
        words: [TranscriptWord]?,
        activeTime: Double?,
        enableWordLinks: Bool,
        highlightQuery: String
    ) -> Text {
        let needle = highlightQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let validWords = (words?.isEmpty == false) ? words : nil
        let shouldMapWords = validWords != nil && (activeTime != nil || enableWordLinks)

        guard shouldMapWords || !needle.isEmpty else {
            return Text(text)
        }

        var attributed = AttributedString(text)
        let baseColor = Theme.textPrimary.opacity(0.92)
        var styled = false

        if !needle.isEmpty {
            let tokens = needle.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            for token in tokens {
                var searchStart = attributed.startIndex
                while searchStart < attributed.endIndex,
                    let range = attributed[searchStart...].range(
                        of: token,
                        options: [.caseInsensitive, .diacriticInsensitive])
                {
                    attributed[range].backgroundColor = Theme.accent.opacity(0.24)
                    attributed[range].foregroundColor = Color.white
                    styled = true
                    searchStart = range.upperBound
                }
            }
        }

        if let validWords, shouldMapWords {
            let mapped = mapWords(validWords, in: text)
            let activeIdx = activeTime.flatMap { activeWordIndex(in: validWords, at: $0) }

            for item in mapped {
                guard let attrRange = Range(item.range, in: attributed) else { continue }
                let isSpokenNow = item.index == activeIdx

                if enableWordLinks, let url = seekURL(seconds: item.word.start) {
                    attributed[attrRange].link = url
                    attributed[attrRange].underlineStyle = .none
                    if !isSpokenNow && attributed[attrRange].foregroundColor == nil {
                        attributed[attrRange].foregroundColor = baseColor
                    }
                    styled = true
                }
                if isSpokenNow {
                    attributed[attrRange].backgroundColor = Theme.accent.opacity(0.34)
                    attributed[attrRange].foregroundColor = Color.white
                    styled = true
                }
            }
        }

        return styled ? Text(attributed) : Text(text)
    }

    private static func alphanumericCore(of text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
