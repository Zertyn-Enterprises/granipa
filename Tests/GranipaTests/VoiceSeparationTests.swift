import FluidAudio
import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct VoiceSeparationTests {
    // MARK: - Speech without the silence around it

    private func line(_ words: [(String, Double, Double)], speaker: String = "Them") -> TranscriptSegment {
        TranscriptSegment.new(
            meetingID: "m", channel: .system, speaker: speaker,
            text: words.map(\.0).joined(separator: " "),
            startSeconds: words.first?.1 ?? 0, endSeconds: words.last?.2 ?? 0, isFinal: true,
            words: words.map { TranscriptWord(text: $0.0, start: $0.1, end: $0.2) })
    }

    @Test func speechTimelineKeepsOnlyTheWordsAndMapsBack() {
        let timeline = SpeechTimeline(
            segments: [line([("one", 10, 11), ("two", 11.1, 12)]), line([("three", 60, 61)])],
            recordingDuration: 61.05)
        #expect(timeline.ranges.count == 2)
        #expect(abs(timeline.ranges[0].lowerBound - 9.85) < 1e-9)
        #expect(abs(timeline.ranges[0].upperBound - 12.15) < 1e-9)
        #expect(abs(timeline.ranges[1].lowerBound - 59.85) < 1e-9)
        #expect(timeline.ranges[1].upperBound == 61.05)
        #expect(abs(timeline.duration - 3.5) < 1e-9)
        #expect(abs(timeline.meetingTime(at: 0.15, opening: true) - 10) < 1e-9)
        #expect(abs(timeline.meetingTime(at: 2.45, opening: true) - 60) < 1e-9)
        // At the seam a span closes before the silence and opens after it.
        #expect(abs(timeline.meetingTime(at: 2.2999999, opening: false) - 12.15) < 1e-3)
        #expect(abs(timeline.meetingTime(at: 2.3000001, opening: true) - 59.85) < 1e-3)
    }

    @Test func speechTimelineFallsBackToTheLineWithoutWordTimings() {
        var untimed = line([("one", 5, 6)])
        untimed.words = nil
        let timeline = SpeechTimeline(segments: [untimed], recordingDuration: 100)
        #expect(timeline.ranges.count == 1)
        #expect(abs(timeline.duration - 1.3) < 1e-9)
        #expect(SpeechTimeline(segments: [], recordingDuration: 100).ranges.isEmpty)
    }

    @Test func speechSourceReadsAcrossTheSeams() throws {
        let recording = ArrayAudioSampleSource(samples: (0..<1000).map(Float.init))
        // At 10 Hz: samples 98–121 and 598–611.
        let timeline = SpeechTimeline(
            segments: [line([("one", 10, 12)]), line([("two", 60, 61)])], recordingDuration: 100)
        let speech = SpeechSampleSource(recording: recording, timeline: timeline, sampleRate: 10)
        let expected = (98..<121).map(Float.init) + (598..<611).map(Float.init)
        #expect(speech.sampleCount == expected.count)
        var all = [Float](repeating: -1, count: expected.count + 3)
        try all.withUnsafeMutableBufferPointer {
            try speech.copySamples(into: $0.baseAddress!, offset: 0, count: expected.count + 3)
        }
        #expect(all == expected + [0, 0, 0])
        for offset in 0..<expected.count {
            var window = [Float](repeating: -1, count: 5)
            try window.withUnsafeMutableBufferPointer {
                try speech.copySamples(into: $0.baseAddress!, offset: offset, count: 5)
            }
            #expect(window == Array((expected + [0, 0, 0, 0, 0])[offset..<offset + 5]))
        }
    }

    // MARK: - From the diarizer's clusters to people

    private func sample(_ cluster: String, _ start: Double, _ end: Double, _ vector: [Float]) -> VoiceSample {
        VoiceSample(cluster: cluster, start: start, end: end, embedding: vector)
    }

    @Test func clustersOfOneVoiceJoinAndDifferentVoicesDoNot() {
        // S1 and S3 are 0.8 alike; S2 is 0.6 like either.
        let voices = VoiceGrouping.voices(
            spans: [
                SpeakerSpan(speakerID: "S2", start: 0, end: 20),
                SpeakerSpan(speakerID: "S1", start: 20, end: 40),
                SpeakerSpan(speakerID: "S3", start: 40, end: 60),
            ],
            samples: [
                sample("S2", 0, 20, [0.6, 0, 0.8]), sample("S1", 20, 40, [1, 0, 0]),
                sample("S3", 40, 60, [0.8, 0.6, 0]),
            ])
        #expect(voices.map(\.id) == ["1", "2"])
        #expect(voices[0].spans == [SpeakerSpan(speakerID: "1", start: 0, end: 20)])
        #expect(voices[1].spans == [SpeakerSpan(speakerID: "2", start: 20, end: 60)])
    }

    @Test func aPassingVoiceIsNobody() {
        let samples = [sample("S1", 0, 20, [1, 0]), sample("S2", 20, 25, [0, 1])]
        let spans = [
            SpeakerSpan(speakerID: "S1", start: 0, end: 20), SpeakerSpan(speakerID: "S2", start: 20, end: 25),
        ]
        let voices = VoiceGrouping.voices(spans: spans, samples: samples)
        #expect(voices.map(\.id) == ["1", nil])
        #expect(
            voices.flatMap(\.spans) == [
                SpeakerSpan(speakerID: "1", start: 0, end: 20), SpeakerSpan(speakerID: nil, start: 20, end: 25),
            ])
        // Nor does it take its words with it into the other's name.
        let mixed = line([("Mine,", 1, 10), ("mine.", 10, 19), ("Not", 20.5, 22), ("mine.", 22, 24)])
        let result = SpeakerMapping.relabel(segments: [mixed], spans: voices.flatMap(\.spans))
        #expect(result.map(\.speaker) == ["Speaker 1", "Them"])
        #expect(result.map(\.text) == ["Mine, mine.", "Not mine."])
        // Unless nobody speaks for longer in the whole call.
        let short = VoiceGrouping.voices(spans: [spans[1]], samples: [samples[1]], firstNumber: 4)
        #expect(short.map(\.id) == ["4"])
    }

    @Test func speechNeverComparedWithAVoiceIsNotGivenToOne() {
        // The diarizer files what it could not compare under its first cluster.
        let voices = VoiceGrouping.voices(
            spans: [SpeakerSpan(speakerID: "S1", start: 0, end: 50)],
            samples: [sample("S1", 0, 20, [1, 0]), sample("S1", 30, 50, [1, 0])])
        #expect(
            voices.flatMap(\.spans) == [
                SpeakerSpan(speakerID: "1", start: 0, end: 20), SpeakerSpan(speakerID: "1", start: 30, end: 50),
            ])
    }

    // MARK: - Saving without undoing what someone typed meanwhile

    @Test func savingSplitsLinesButKeepsTheOnesRenamedMeanwhile() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Invented", language: "en-US")
        try db.save(meeting)
        var lines = (0..<3).map { index in
            line([("Hello.", Double(index) * 10, Double(index) * 10 + 1), ("Goodbye.", Double(index) * 10 + 2, Double(index) * 10 + 3)])
        }
        for index in lines.indices {
            lines[index].meetingID = meeting.id
            try db.save(lines[index])
        }
        let relabeled = SpeakerMapping.relabel(
            segments: lines,
            spans: (0..<3).flatMap { index in
                [
                    SpeakerSpan(speakerID: "1", start: Double(index) * 10, end: Double(index) * 10 + 1.5),
                    SpeakerSpan(speakerID: "2", start: Double(index) * 10 + 1.5, end: Double(index) * 10 + 4),
                ]
            })
        #expect(relabeled.count == 6)
        // Someone names the second line while the voices are being told apart.
        var renamed = lines[1]
        renamed.speaker = "Nora"
        try db.save(renamed)

        try DiarizationService.persistPreservingManualEdits(
            meetingID: meeting.id, original: lines, relabeled: relabeled, database: db)

        let saved = try db.fetchSegments(meetingID: meeting.id)
        #expect(saved.map(\.speaker) == ["Speaker 1", "Speaker 2", "Nora", "Speaker 1", "Speaker 2"])
        #expect(saved.map(\.text).joined(separator: " ") == lines.map(\.text).joined(separator: " "))
        #expect(saved[2] == renamed)
    }

    @Test func transcribingAgainKeepsTheNamesWhenVoicesAreNotToldApart() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Invented", language: "en-US")
        try db.save(meeting)
        func row(_ channel: AudioChannel, _ speaker: String, _ text: String, _ start: Double) -> TranscriptSegment {
            var row = line([(text, start, start + 4)], speaker: speaker)
            row.meetingID = meeting.id
            row.channel = channel
            return row
        }
        let replaced = [
            row(.system, "Nora", "Hello", 0), row(.system, "Them", "Hm", 5), row(.mic, "Sam", "Hi", 10),
        ]
        // An earlier recording's line, at the same time, is not theirs.
        let earlier = row(.system, "Them", "Earlier", 0)
        let fresh = [
            row(.system, "Them", "Hello.", 0.1), row(.system, "Them", "Hmm.", 5.2), row(.mic, "Me", "Hi!", 10),
        ]
        try db.saveSegments(fresh + [earlier])
        try DiarizationService.restoreNames(
            meetingID: meeting.id, replaced: replaced, earlierPassIDs: [earlier.id], database: db)
        let saved = Dictionary(
            uniqueKeysWithValues: try db.fetchSegments(meetingID: meeting.id).map { ($0.text, $0.speaker) })
        #expect(saved == ["Earlier": "Them", "Hello.": "Nora", "Hmm.": "Them", "Hi!": "Sam"])

        // Once a channel has speakers, what someone types wins.
        try db.renameSpeaker(meetingID: meeting.id, from: "Nora", to: "Ines")
        try DiarizationService.restoreNames(
            meetingID: meeting.id, replaced: replaced, earlierPassIDs: [earlier.id], database: db)
        #expect(try db.fetchSegments(meetingID: meeting.id).contains { $0.speaker == "Ines" && $0.text == "Hello." })
    }

    @Test func whatFailedIsLoggedWithoutQuotingTheMeeting() {
        let quoted = DiarizationService.errorKind(LLMError.nonZeroExit(1, "Nora said the budget is closed"))
        #expect(quoted == "LLMError.nonZeroExit")
        #expect(DiarizationService.errorKind(LLMError.emptyOutput) == "LLMError")
        let missing = DiarizationService.errorKind(CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "/Nora"]))
        #expect(!missing.contains("Nora"))
    }
}
