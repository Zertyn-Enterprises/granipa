import Foundation
import Testing

@testable import Granipa

@Suite struct SpeakerMappingTests {
    private func segment(_ text: String, _ start: Double, _ end: Double) -> TranscriptSegment {
        TranscriptSegment.new(
            meetingID: "m", channel: .system, speaker: "Them",
            text: text, startSeconds: start, endSeconds: end, isFinal: true)
    }

    @Test func relabelsByDominantOverlap() {
        let segments = [segment("hello", 0, 4), segment("world", 5, 9)]
        let spans = [
            SpeakerSpan(speakerID: "1", start: 0, end: 4.5),
            SpeakerSpan(speakerID: "2", start: 4.5, end: 10),
        ]
        let result = SpeakerMapping.relabel(segments: segments, spans: spans)
        #expect(result.map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    @Test func keepsThemWhenNoMeaningfulOverlap() {
        let segments = [segment("orphan", 100, 104)]
        let spans = [SpeakerSpan(speakerID: "1", start: 0, end: 10)]
        let result = SpeakerMapping.relabel(segments: segments, spans: spans)
        #expect(result[0].speaker == "Them")
    }

    @Test func mixedOverlapPicksLargestShare() {
        let segments = [segment("split", 0, 10)]
        let spans = [
            SpeakerSpan(speakerID: "1", start: 0, end: 3),
            SpeakerSpan(speakerID: "2", start: 3, end: 10),
        ]
        let result = SpeakerMapping.relabel(segments: segments, spans: spans)
        #expect(result[0].speaker == "Speaker 2")
    }

    @Test func parsesNamesAndFiltersJunk() {
        let raw = """
            Sure! Here you go:
            {"Speaker 1": "Maria", "Speaker 2": null, "Speaker 3": "unknown", "Speaker 4": ""}
            """
        let names = SpeakerMapping.parseNames(
            raw, speakerLabels: ["Speaker 1", "Speaker 2", "Speaker 3", "Speaker 4"])
        #expect(names == ["Speaker 1": "Maria"])
    }

    @Test func appliesNamesOnlyToMatchingLabels() {
        let segments = [segment("hola", 0, 2), segment("adios", 3, 5)]
        var relabeled = SpeakerMapping.relabel(
            segments: segments,
            spans: [
                SpeakerSpan(speakerID: "1", start: 0, end: 2.5),
                SpeakerSpan(speakerID: "2", start: 2.5, end: 5),
            ])
        relabeled = SpeakerMapping.applyNames(["Speaker 1": "Maria"], to: relabeled)
        #expect(relabeled.map(\.speaker) == ["Maria", "Speaker 2"])
    }

    @Test func aNameGivenToTwoVoicesOrAlreadyTakenNamesNeither() {
        let labels = ["Speaker 1", "Speaker 2", "Speaker 3"]
        #expect(
            SpeakerMapping.parseNames(
                #"{"Speaker 1": "Maria", "Speaker 2": "maria", "Speaker 3": "Leo"}"#, speakerLabels: labels)
                == ["Speaker 3": "Leo"])
        #expect(
            SpeakerMapping.parseNames(
                #"{"Speaker 1": "Maria", "Speaker 3": "Leo"}"#, speakerLabels: labels, taken: ["Maria"])
                == ["Speaker 3": "Leo"])
    }

    // MARK: - Splitting a line between the people in it

    /// One word every 0.5 s, each lasting 0.4 s.
    private func timed(_ text: String, from start: Double = 0) -> TranscriptSegment {
        let words = text.split(separator: " ").enumerated().map { index, word in
            TranscriptWord(
                text: String(word), start: start + Double(index) * 0.5,
                end: start + Double(index) * 0.5 + 0.4)
        }
        var line = segment(text, start, (words.last?.end ?? start) + 0.3)
        line.words = words
        return line
    }

    @Test func splitsALineWhereTheVoiceChanges() {
        let line = timed("The report is ready. I will send it today.")
        let result = SpeakerMapping.relabel(
            segments: [line],
            spans: [
                SpeakerSpan(speakerID: "1", start: 0, end: 2),
                SpeakerSpan(speakerID: "2", start: 2, end: 5),
            ])
        #expect(result.map(\.speaker) == ["Speaker 1", "Speaker 2"])
        #expect(result.map(\.text) == ["The report is ready.", "I will send it today."])
        #expect(result.map(\.text).joined(separator: " ") == line.text)
        #expect(result.flatMap { $0.words ?? [] } == line.words)
        // The first piece is the original row; the pieces cover the same time.
        #expect(result[0].id == line.id)
        #expect(result[1].id != line.id)
        #expect(result[0].startSeconds == line.startSeconds)
        #expect(result[0].endSeconds == 1.9)
        #expect(result[1].startSeconds == 2)
        #expect(result[1].endSeconds == line.endSeconds)
    }

    @Test func someoneJoiningLateGetsTheirOwnLines() {
        let lines = (0..<20).map { timed("We keep going over the plan.", from: Double($0) * 10) }
        let result = SpeakerMapping.relabel(
            segments: lines,
            spans: [
                SpeakerSpan(speakerID: "1", start: 0, end: 150),
                SpeakerSpan(speakerID: "2", start: 150, end: 200),
            ])
        #expect(result.map(\.speaker) == Array(repeating: "Speaker 1", count: 15) + Array(repeating: "Speaker 2", count: 5))
        #expect(result.map(\.id) == lines.map(\.id))
    }

    @Test func aStrayWordInsideASentenceDoesNotSplitIt() {
        let result = SpeakerMapping.relabel(
            segments: [timed("We should call the supplier tomorrow morning.")],
            spans: [
                SpeakerSpan(speakerID: "1", start: 0, end: 1),
                SpeakerSpan(speakerID: "2", start: 1, end: 1.4),
                SpeakerSpan(speakerID: "1", start: 1.4, end: 4),
            ])
        #expect(result.map(\.speaker) == ["Speaker 1"])
    }

    @Test func wordsNoVoiceAccountsForStayUnnamed() {
        let result = SpeakerMapping.relabel(
            segments: [timed("The budget is closed. Right, right, right. Send me the file.")],
            spans: [
                SpeakerSpan(speakerID: "1", start: 0, end: 2),
                SpeakerSpan(speakerID: "2", start: 3.5, end: 6),
            ])
        #expect(result.map(\.speaker) == ["Speaker 1", "Them", "Speaker 2"])
        #expect(result.map(\.text) == ["The budget is closed.", "Right, right, right.", "Send me the file."])
    }

    @Test func oneVoiceNeverSplitsALine() {
        let line = timed("The budget is closed. Right, right, right. Send me the file.")
        let result = SpeakerMapping.relabel(
            segments: [line],
            spans: [SpeakerSpan(speakerID: "1", start: 0, end: 2), SpeakerSpan(speakerID: "1", start: 3.5, end: 6)])
        var expected = line
        expected.speaker = "Speaker 1"
        #expect(result == [expected])
    }

    @Test func aLineWithoutWordTimingsSharedByTwoStaysUnnamed() {
        let spans = [
            SpeakerSpan(speakerID: "1", start: 0, end: 5),
            SpeakerSpan(speakerID: "2", start: 5, end: 10),
        ]
        #expect(SpeakerMapping.relabel(segments: [segment("half and half", 0, 10)], spans: spans)[0].speaker == "Them")
        // Timings that do not rebuild the text cannot split it either.
        var edited = timed("one two three four")
        edited.text = "one two four"
        let result = SpeakerMapping.relabel(
            segments: [edited],
            spans: [SpeakerSpan(speakerID: "1", start: 0, end: 1), SpeakerSpan(speakerID: "2", start: 1, end: 2)])
        #expect(result == [edited])
    }

    @Test func twoVoicesThatCoincideNameNobody() {
        let line = timed("We should call the supplier. Tomorrow morning is fine.")
        for voices in [["1", "2"], ["2", "1"]] {
            let result = SpeakerMapping.relabel(
                segments: [line], spans: voices.map { SpeakerSpan(speakerID: $0, start: 0, end: 5) })
            #expect(result == [line])
        }
        // Only where they coincide: the rest still has an owner.
        let partly = SpeakerMapping.relabel(
            segments: [line],
            spans: [SpeakerSpan(speakerID: "1", start: 0, end: 5), SpeakerSpan(speakerID: "2", start: 2.5, end: 5)])
        #expect(partly.map(\.speaker) == ["Speaker 1", "Them"])
        #expect(partly.map(\.text) == ["We should call the supplier.", "Tomorrow morning is fine."])
    }

    @Test func whatNobodySaysIsNotGivenToTheOnlyVoice() {
        // 20 s of one person and 5 s of somebody heard too little to be anyone.
        let line = timed(
            String(repeating: "We keep going over the plan today again. ", count: 5) + "No, wait, let me check that with the team.")
        let spans = [
            SpeakerSpan(speakerID: "1", start: 0, end: 20), SpeakerSpan(speakerID: nil, start: 20, end: 25),
        ]
        let result = SpeakerMapping.relabel(segments: [line], spans: spans)
        #expect(result.map(\.speaker) == ["Speaker 1", "Them"])
        #expect(result.last?.text == "No, wait, let me check that with the team.")
        #expect(result.map(\.text).joined(separator: " ") == line.text)
        // Without word timings the line is named only if it is mostly theirs.
        #expect(SpeakerMapping.relabel(segments: [segment("x", 0, 25)], spans: spans)[0].speaker == "Speaker 1")
        #expect(SpeakerMapping.relabel(segments: [segment("x", 15, 25)], spans: spans)[0].speaker == "Them")
    }

    // MARK: - Names of a transcript that is made again

    private func named(_ name: String, _ start: Double, _ end: Double) -> TranscriptSegment {
        var line = segment("before", start, end)
        line.speaker = name
        return line
    }

    @Test func aNameFollowsTheVoiceItWasOn() {
        // The old transcript had everything under Nora but two lines of Leo's.
        let previous = [named("Nora", 0, 30), named("Leo", 30, 40), named("Nora", 40, 60), named("Leo", 60, 70)]
        let now = [
            named("Speaker 1", 0, 20), named("Speaker 3", 20, 30), named("Speaker 2", 30, 40),
            named("Speaker 1", 40, 60), named("Speaker 2", 60, 70), named("Them", 70, 71),
        ]
        #expect(
            SpeakerMapping.voiceNames(from: previous, for: now) == ["Speaker 1": "Nora", "Speaker 2": "Leo"])
        #expect(
            SpeakerMapping.keepingNames(of: previous, in: now).map(\.speaker)
                == ["Nora", "Speaker 3", "Leo", "Nora", "Leo", "Them"])
    }

    @Test func aNameWhoseVoiceIsNotFoundStaysOnItsWords() {
        let line = timed("The budget is closed. Send me the file.")
        let previous = [named("Nora", 0, 2), named("Leo", 2, 4.5)]
        // Nobody told apart.
        let untold = SpeakerMapping.keepingNames(of: previous, in: [line])
        #expect(untold.map(\.speaker) == ["Nora", "Leo"])
        #expect(untold.map(\.text) == ["The budget is closed.", "Send me the file."])
        // Both taken for one voice, mostly Leo's.
        var merged = line
        merged.speaker = "Speaker 1"
        #expect(SpeakerMapping.keepingNames(of: previous, in: [merged]).map(\.speaker) == ["Nora", "Leo"])
        // Labels the app puts for want of a name are not names.
        let plain = [named("Speaker 1", 0, 2), named("Them", 2, 4.5)]
        #expect(SpeakerMapping.keepingNames(of: plain, in: [line]) == [line])
    }
}
