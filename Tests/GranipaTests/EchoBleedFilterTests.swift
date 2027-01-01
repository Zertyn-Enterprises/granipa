import AVFoundation
import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct EchoBleedFilterTests {
    private func segment(
        _ channel: AudioChannel, _ text: String, _ start: Double, _ end: Double
    ) -> TranscriptSegment {
        let tokens = text.split(separator: " ")
        let pace = (end - start) / Double(tokens.count)
        return timedSegment(channel, tokens.enumerated().map {
            (String($0.element), start + Double($0.offset) * pace)
        }, wordSeconds: pace)
    }

    /// Ten-millisecond powers with a changing syllable envelope. The room
    /// returns the sound 100 ms later, 30 dB down.
    private func tracks(
        _ others: [TranscriptSegment], own: [TranscriptSegment] = [],
        headphonesAt: Double = .infinity, until: Double = 0
    ) -> (mic: [Float], system: [Float]) {
        let duration = max(until, (others + own).map(\.endSeconds).max() ?? 0)
        var system = [Float](repeating: 0, count: Int(duration * 100) + 100)
        var mic = system
        func hops(_ row: TranscriptSegment) -> Range<Int> {
            Int((row.startSeconds * 100).rounded())..<Int((row.endSeconds * 100).rounded())
        }
        for row in others {
            for i in hops(row) {
                system[i] = Float(1 + (i * i + 17 * i) % 97) / 1_000
                if Double(i) / 100 < headphonesAt { mic[i + 10] = system[i] / 1_000 }
            }
        }
        for row in own {
            for i in hops(row) { mic[i] += Float(1 + (i * 13) % 31) / 1_000 }
        }
        return (mic, system)
    }

    private func clean(
        _ mic: [TranscriptSegment], _ system: [TranscriptSegment],
        own: [TranscriptSegment] = [], headphonesAt: Double = .infinity
    ) -> [TranscriptSegment] {
        EchoBleedFilter.clean(mic: mic, system: system) {
            let sound = tracks(system, own: own, headphonesAt: headphonesAt, until: mic.last?.endSeconds ?? 0)
            return SpeakerEcho(mic: sound.mic, system: sound.system)
        }
    }

    private func write(_ powers: [Float], to path: String) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let count = AVAudioFrameCount(powers.count * 80)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let samples = try #require(buffer.floatChannelData)[0]
        for i in 0..<Int(count) { samples[i] = sqrt(powers[i / 80]) * (i.isMultiple(of: 2) ? 1 : -1) }
        let file = try AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: format.settings)
        try file.write(from: buffer)
        file.close()
    }

    @Test func removesSpeakerBleedAndKeepsTheUsersWords() {
        let mic = [segment(.mic, "Hola, hola. ¿Qué tal? ¿Cómo estás tú?", 0, 4)]
        let system = [segment(.system, "Qué tal, cómo estás tú", 1, 4)]
        let cleaned = clean(mic, system)
        #expect(cleaned.map(\.text) == ["Hola, hola."])
        // Bounds follow the kept words: 2 of 7 tokens over 0–4 s.
        #expect(cleaned.first?.startSeconds == 0)
        #expect(abs((cleaned.first?.endSeconds ?? 0) - 8.0 / 7.0) < 0.001)
    }

    @Test func theOtherSideRepeatingTheUserLaterIsNotBleed() {
        let mic = [segment(.mic, "we should go now", 3, 5)]
        let system = [segment(.system, "we should go now", 5.5, 7.5)]
        #expect(clean(mic, system) == mic)
    }

    @Test func anImmediateRepeatByTheOtherSideIsNotBleed() {
        // Back to back: the user at 3–5 s, the other side echoing the words at 5–7 s.
        let mic = [segment(.mic, "vale perfecto lo cerramos", 3, 5)]
        let system = [segment(.system, "vale perfecto lo cerramos", 5, 7)]
        #expect(clean(mic, system) == mic)
    }

    @Test func deletingAMeetingRemovesItsTranscriptBackup() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bleed-delete-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent(
            EchoBleedFilter.backupFileName(meetingID: "gone", date: Date(timeIntervalSince1970: 1)))
        let second = directory.appendingPathComponent(
            EchoBleedFilter.backupFileName(meetingID: "gone", date: Date(timeIntervalSince1970: 2)))
        let legacy = directory.appendingPathComponent("gone-mic-before-bleed-filter-123.json")
        let other = directory.appendingPathComponent(
            EchoBleedFilter.backupFileName(meetingID: "kept"))
        for url in [first, second, legacy, other] { try Data("[]".utf8).write(to: url) }

        try EchoBleedFilter.removeBackups(meetingID: "gone", from: directory)

        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func aPassThatOutlivedItsMeetingLeavesNoBackup() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let kept = Meeting.new(title: "Kept", language: "es-ES")
        let deleted = Meeting.new(title: "Deleted", language: "es-ES")
        try db.save(kept)
        try db.save(deleted)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bleed-orphan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keptBackup = directory.appendingPathComponent(
            EchoBleedFilter.backupFileName(meetingID: kept.id))
        let orphan = directory.appendingPathComponent(
            EchoBleedFilter.backupFileName(meetingID: deleted.id))
        for url in [keptBackup, orphan] { try Data("[]".utf8).write(to: url) }
        try db.deleteMeeting(id: deleted.id)

        for meeting in [kept, deleted] {
            try EchoBleedFilter.removeOrphanedBackups(
                meetingID: meeting.id, database: db, backupDirectory: directory)
        }

        #expect(FileManager.default.fileExists(atPath: keptBackup.path))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }

    private func timedSegment(
        _ channel: AudioChannel, _ words: [(String, Double)], wordSeconds: Double = 0.3
    ) -> TranscriptSegment {
        let timed = words.map { TranscriptWord(text: $0.0, start: $0.1, end: $0.1 + wordSeconds) }
        return TranscriptSegment.new(
            meetingID: "m", channel: channel, speaker: channel == .mic ? "Me" : "Them",
            text: timed.map(\.text).joined(separator: " "),
            startSeconds: timed.first?.start ?? 0, endSeconds: timed.last?.end ?? 0,
            isFinal: true, words: timed)
    }

    @Test func automaticCleanupLeavesCoarseTimedSegmentsAlone() {
        var mic = [segment(.mic, "te comparto pantalla ahora mismo", 10, 13)]
        mic[0].words = nil
        let system = [segment(.system, "Vale, te comparto pantalla ahora mismo.", 9.5, 13)]
        #expect(clean(mic, system) == mic)
    }

    @Test func overlappingRecordingPassesAreNotFiltered() {
        // A second recording pass restarts at 0 s: its mic rows overlap the first's.
        let mic = [
            timedSegment(
                .mic,
                [("primera", 0.0), ("grabación", 0.8), ("de", 1.6), ("esta", 2.4), ("reunión", 3.2)]),
            timedSegment(.mic, [("lo", 0.15), ("enviamos", 0.45), ("el", 0.75), ("lunes", 1.05)]),
        ]
        let system = [timedSegment(.system, [("lo", 0.0), ("enviamos", 0.3), ("el", 0.6), ("lunes", 0.9)])]
        #expect(clean(mic, system) == mic)
    }

    @Test func wordTimedEchoIsRemoved() {
        // Speaker bleed: each system word reappears in the mic ~0.15 s later.
        let system = [timedSegment(.system, [("lo", 1.0), ("enviamos", 1.3), ("el", 1.6), ("lunes", 1.9)])]
        let mic = [timedSegment(.mic, [("vale", 0.2), ("lo", 1.15), ("enviamos", 1.45), ("el", 1.75), ("lunes", 2.05)])]
        let cleaned = clean(mic, system)
        #expect(cleaned.map(\.text) == ["vale"])
        #expect(cleaned.first?.words?.map(\.text) == ["vale"])
    }

    @Test func wordTimedReadBackAfterTheOtherTurnStays() {
        // The user repeats the other side's line right after it ends: a turn
        // later, not an echo — even though the meeting is mostly bleed.
        let system = [
            timedSegment(.system, [("lo", 0.0), ("enviamos", 0.3), ("el", 0.6), ("lunes", 0.9)]),
            timedSegment(.system, [("y", 5.0), ("el", 5.3), ("contrato", 5.6), ("también", 5.9)]),
        ]
        let mic = [
            timedSegment(.mic, [("lo", 1.4), ("enviamos", 1.7), ("el", 2.0), ("lunes", 2.3)]),
            timedSegment(.mic, [("y", 5.1), ("el", 5.4), ("contrato", 5.7), ("también", 6.0)]),
        ]
        let cleaned = clean(mic, system, own: [mic[0]])
        #expect(cleaned.map(\.text) == ["lo enviamos el lunes"])
    }

    @Test func userWordsOnBothSidesOfBleedBecomeTwoTimedSegments() {
        let mic = [segment(.mic, "primero yo uno dos tres cuatro luego yo", 0, 8)]
        let system = [segment(.system, "uno dos tres cuatro", 2, 6)]
        let cleaned = clean(mic, system)
        #expect(cleaned.map(\.text) == ["primero yo", "luego yo"])
        #expect(cleaned.map(\.startSeconds) == [0, 6])
        #expect(cleaned.map(\.endSeconds) == [2, 8])
        #expect(cleaned.first?.id == mic.first?.id)
        #expect(Set(cleaned.map(\.id)).count == 2)
    }

    @Test func dropsASegmentThatIsOnlyBleed() {
        let mic = [segment(.mic, "te comparto pantalla ahora mismo", 10, 13)]
        let system = [segment(.system, "Vale, te comparto pantalla ahora mismo.", 9.5, 13)]
        #expect(clean(mic, system).isEmpty)
    }

    @Test func sameWordsAtAnotherTimeAreNotBleed() {
        let mic = [segment(.mic, "te comparto pantalla ahora mismo", 10, 13)]
        let system = [segment(.system, "te comparto pantalla ahora mismo", 60, 63)]
        #expect(clean(mic, system) == mic)
    }

    @Test func shortCoincidencesStay() {
        let mic = [segment(.mic, "Sí, vale.", 5, 6)]
        let system = [segment(.system, "sí vale", 5, 6)]
        #expect(clean(mic, system, own: mic) == mic)
    }

    /// Eight words of the other side, as the microphone hears them back.
    private let counting = "uno dos tres cuatro casa cinco seis siete"

    @Test func misheardLeftoversOfAnEchoGoWithIt() {
        let system = [segment(.system, counting, 0, 5)]
        for heard in [
            "uno dos tres cuatro caza cinco seis siete",
            "mundo dos tres cuatro casa cinco sois siempre",
        ] {
            #expect(clean([segment(.mic, heard, 0.1, 5.1)], system).isEmpty)
        }
        // Three words in a row are no longer a stray leftover.
        let long = [segment(.mic, "uno dos tres cuatro caza quince sois siete", 0.1, 5.1)]
        #expect(clean(long, system).map(\.text) == ["caza quince sois"])
    }

    @Test func anAnswerLeftOverFromAnEchoStays() {
        // As quiet as the echo: only the words can tell them apart.
        let system = [segment(.system, counting, 0, 5)]
        for answer in [
            "Sí,", "Si", "no", "Vale.", "ok", "Yeah,", "¿No?", "sí claro", "De acuerdo.",
            "Por supuesto", "Thank you.", "Of course", "I agree",
            // Not in any list: they just don't read like the other side.
            "Eso es", "Lo veo", "Me too", "Got it", "Mañana", "Totalmente", "equis",
        ] {
            var mic = segment(.mic, counting, 0.1, 5.1)
            let words = answer.split(separator: " ")
            let pace = 0.625 / Double(words.count)
            mic.words?.replaceSubrange(4...4, with: words.enumerated().map {
                let start = 2.6 + Double($0.offset) * pace
                return TranscriptWord(text: String($0.element), start: start, end: start + pace)
            })
            #expect(clean([mic], system).map(\.text) == [answer])
        }
    }

    @Test func aShortAnswerThatReadsLikeTheOtherSideStays() {
        for (said, answer) in [("así", "Sí."), ("así", "si"), ("know", "No."), ("okey", "ok"), ("tank", "Thank")] {
            let theirs = counting.replacingOccurrences(of: "casa", with: said)
            let mine = counting.replacingOccurrences(of: "casa", with: answer)
            let kept = clean([segment(.mic, mine, 0.1, 5.1)], [segment(.system, theirs, 0, 5)])
            #expect(kept.map(\.text) == [answer])
        }
    }

    @Test func aWordLikeTheOtherSidesDoesNotTakeTheOneBesideItAlong() {
        // One word a second, with others in the time of "casa" (4 to 5 s).
        // The two sides say "llamo" half a second apart: too far to be the
        // same sound, close enough for one to be a misheard echo of the other.
        func phrase(_ channel: AudioChannel, _ words: [(String, Double)], at delay: Double = 0) -> TranscriptSegment {
            var row = segment(channel, counting, delay, 8 + delay)
            let ends = words.dropFirst().map(\.1) + [5]
            row.words?.replaceSubrange(4...4, with: zip(words, ends).map {
                TranscriptWord(text: $0.0, start: $0.1 + delay, end: $1 + delay)
            })
            return row
        }
        let calls = phrase(.system, [("llamo", 4)])
        let callsTomorrow = phrase(.system, [("llamo", 4), ("mañana", 4.5)])
        let mine = phrase(.mic, [("llamo", 4.5), ("yo", 4.75)], at: 0.1)
        for theirs in [calls, callsTomorrow] {
            #expect(clean([mine], [theirs]).map(\.text) == ["llamo yo"])
        }
        // When each of the two reads like the other side, both go.
        let misheard = phrase(.mic, [("llama", 4), ("mañanas", 4.5)], at: 0.1)
        #expect(clean([misheard], [callsTomorrow]).isEmpty)
    }

    @Test func aWordSaidOverTheOtherSideStaysWhenTheEchoGoes() {
        let system = [segment(.system, counting, 0, 5)]
        let mic = [segment(.mic, "uno dos tres cuatro caza cinco seis siete", 0.1, 5.1)]
        #expect(clean(mic, system).isEmpty)
        // Barely louder than the echo, so the words around it are still cut.
        var audio = tracks(system)
        for i in 260..<322 { audio.mic[i] += 0.00025 }
        let kept = EchoBleedFilter.clean(mic: mic, system: system) {
            SpeakerEcho(mic: audio.mic, system: audio.system)
        }
        #expect(kept.map(\.text) == ["caza"])
    }

    @Test func anExtraWordAmongEchoesThatAreAllMatchedStays() {
        // Too quiet to stand out from the echo, but every word of the other
        // side is already accounted for: this one came from somewhere else.
        let system = [segment(.system, "salimos hacia la costa", 1, 3)]
        var mic = segment(.mic, "salimos hacia la costa", 1.1, 3.1)
        mic.words?.insert(TranscriptWord(text: "hacía", start: 1.9, end: 2.1), at: 2)
        #expect(clean([mic], system).map(\.text) == ["hacía"])
    }

    @Test func leftoversAreOnlyRemovedFromAPhraseThatWasCut() {
        let system = [segment(.system, "cuándo salimos hacia la costa grande", 1, 4)]
        let echo = segment(.mic, "cuándo salimos hacia", 1.1, 2.6)
        let loose = segment(.mic, "las cosas", 2.6, 3.6)
        let mine = segment(.mic, "yo prefiero ir en tren mañana", 5, 8)
        #expect(clean([echo, loose, mine], system, own: [mine]) == [loose, mine])
    }

    @Test func anInterjectionBetweenEchoRunsWhileTheOtherSideIsSilentStays() {
        let system = [
            timedSegment(.system, [("lo", 0.0), ("enviamos", 0.3), ("el", 0.6), ("lunes", 0.9)]),
            timedSegment(.system, [("y", 3.0), ("el", 3.3), ("contrato", 3.6), ("también", 3.9)]),
        ]
        let mic = [
            timedSegment(
                .mic,
                [
                    // "no" sits inside the echo-lag window of "lunes": timing alone
                    // cannot tell it from misheard echo, the back-to-back sources can.
                    ("lo", 0.1), ("enviamos", 0.4), ("el", 0.7), ("lunes", 1.0), ("no", 1.4),
                    ("y", 3.1), ("el", 3.4), ("contrato", 3.7), ("también", 4.0),
                ])
        ]
        #expect(clean(mic, system).map(\.text) == ["no"])
    }

    @Test func aGapWithAWordSaidInThePauseIsKeptWhole() {
        // "vaya" is "vale" misheard, but "no" a second later, while the other
        // side is silent, is the user's: the gap stays whole rather than risk
        // deleting the user's words from the stored transcript.
        let system = [
            timedSegment(
                .system,
                [
                    ("lo", 0.0), ("enviamos", 0.3), ("el", 0.6), ("lunes", 0.9), ("vale", 1.2),
                    ("y", 3.5), ("el", 3.8), ("contrato", 4.1), ("también", 4.4),
                ])
        ]
        let mic = [
            timedSegment(
                .mic,
                [
                    ("lo", 0.1), ("enviamos", 0.4), ("el", 0.7), ("lunes", 1.0), ("vaya", 1.3),
                    ("no", 2.4), ("y", 3.6), ("el", 3.9), ("contrato", 4.2), ("también", 4.5),
                ])
        ]
        #expect(clean(mic, system).map(\.text) == ["vaya no"])
    }

    @Test func headphoneMeetingKeepsTheUsersReadBacks() {
        // Mostly the user's own speech; one genuine read-back of the other side.
        let mic = [
            segment(.mic, "Perfecto, yo me encargo de revisar el contrato esta tarde", 0, 4),
            segment(.mic, "y luego te paso las notas con los cambios que veamos", 5, 9),
            segment(.mic, "vale entonces enviamos el lunes", 20, 22),
            segment(.mic, "también quiero hablar del presupuesto del proyecto nuevo", 30, 34),
        ]
        let system = [segment(.system, "entonces enviamos el lunes", 18, 20)]
        #expect(clean(mic, system, own: mic, headphonesAt: 0) == mic)
    }

    @Test func wordsFarApartInsideALongSystemSegmentAreNotBleed() {
        let mic = [segment(.mic, "revisamos los números del trimestre", 2, 5)]
        let long = Array(repeating: "bla", count: 50).joined(separator: " ")
            + " revisamos los números del trimestre"
        let system = [segment(.system, long, 0, 60)]
        #expect(clean(mic, system) == mic)
    }

    @Test func echoIsRemovedHoweverMuchMoreTheUserTalks() {
        let own = (0..<40).map { turn in
            let start = 10 + Double(turn) * 5
            return segment(.mic, "yo sigo contando mi parte del viaje número \(turn)", start, start + 4)
        }
        let system = [segment(.system, "cuándo salimos hacia la costa", 1, 2.5)]
        let echo = segment(.mic, "cuándo salimos hacia la costa", 1.1, 2.6)
        #expect(clean([echo] + own, system, own: own) == own)
    }

    @Test func readBackInsideTheTimingWindowStays() {
        for pace in [0.1, 0.15, 0.2] {
            let end = 1 + 2 * pace
            let question = segment(.system, "el lunes", 1, end)
            let answer = segment(.mic, "el lunes", end + 0.05, end + 0.05 + 2 * pace)
            #expect(clean([answer], [question], own: [answer]) == [answer])
        }
    }

    @Test func aSameWordAnswerInAShortPauseStays() {
        for pause in [0.2, 0.3, 0.4, 0.5] {
            // The mic missed the last echoed word, then heard the user's
            // identical answer. Its timestamp still matches the source.
            let system = [
                segment(.system, "salimos el lunes vale", 1, 2.2),
                segment(.system, "llevo las mochilas", 2.2 + pause, 3.1 + pause),
            ]
            let answer = segment(.mic, "vale", 2.3, 2.19 + pause)
            let parts = [
                segment(.mic, "salimos el lunes", 1.1, 2),
                answer,
                segment(.mic, "llevo las mochilas", 2.3 + pause, 3.2 + pause),
            ]
            var mine = segment(.mic, parts.map(\.text).joined(separator: " "), 1.1, 3.2 + pause)
            mine.words = parts.flatMap { $0.words ?? [] }
            let kept = clean([mine], system, own: [answer]).flatMap { $0.words ?? [] }
            #expect(kept.contains { $0.text == "vale" && $0.start == answer.startSeconds })
        }
    }

    @Test func unisonWithHeadphonesAndAfterSwitchingToThemStays() {
        let system = [
            segment(.system, "cuándo salimos hacia la costa", 1, 2.5),
            segment(.system, "quién lleva las mochilas grandes", 10, 11.5),
        ]
        let first = segment(.mic, system[0].text, 1.1, 2.6)
        let second = segment(.mic, system[1].text, 10.1, 11.6)
        let both = [first, second]
        #expect(clean(both, system, own: both, headphonesAt: 0) == both)
        #expect(clean(both, system, own: [second], headphonesAt: 5) == [second])
    }

    @Test func speakingOverTheSameWordsIsNotEcho() {
        let system = [segment(.system, "vamos a salir el lunes", 1, 2.5)]
        let mine = [segment(.mic, system[0].text, 1.1, 2.6)]
        #expect(clean(mine, system).isEmpty)
        #expect(clean(mine, system, own: mine) == mine)
        let answer = segment(.mic, "salir", 1.7, 2)
        let kept = clean(mine, system, own: [answer])
        #expect(kept.flatMap { $0.words ?? [] }.contains { $0.text == "salir" })
    }

    @Test func aWordStretchedOverAnAudibleReplyIsKept() {
        let system = [segment(.system, "send it tomorrow", 1, 4)]
        let mic = [segment(.mic, system[0].text, 1.1, 4.1)]
        var audio = tracks(system)
        // The middle word spans a pause. The reply is as quiet as the
        // echo elsewhere, so the average level of the word looks normal.
        for i in 230..<270 {
            audio.system[i] = 0
            audio.mic[i + 10] = 0
        }
        for i in 255..<270 { audio.mic[i] = 0.00005 }
        let kept = EchoBleedFilter.clean(mic: mic, system: system) {
            SpeakerEcho(mic: audio.mic, system: audio.system)
        }
        #expect(kept.map(\.text) == ["it"])
    }

    @Test func missingOrSilentTrackDoesNotChangeTheTranscript() {
        let system = [segment(.system, "vamos a salir el lunes", 1, 2.5)]
        let mic = [segment(.mic, system[0].text, 1.1, 2.6)]
        let audio = tracks(system)
        let silent = [Float](repeating: 0, count: audio.mic.count)
        for sound in [
            nil, SpeakerEcho(mic: silent, system: audio.system),
            SpeakerEcho(mic: audio.mic, system: silent),
        ] {
            #expect(EchoBleedFilter.clean(mic: mic, system: system, audio: { sound }) == mic)
        }
    }

    @Test @MainActor func explicitNotesRequestCleansOnlyTimedEcho() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bleed-notes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Saved", language: "en-US")
        meeting.audioMicPath = directory.appendingPathComponent("mic.caf").path
        meeting.audioSystemPath = directory.appendingPathComponent("system.caf").path
        try db.save(meeting)
        var theirs = segment(.system, "send it on Friday", 1, 2.2)
        var mine = segment(.mic, "okay send it on Friday", 0.8, 2.3)
        theirs.meetingID = meeting.id
        mine.meetingID = meeting.id
        let audio = tracks([theirs])
        try write(audio.mic, to: #require(meeting.audioMicPath))
        try write(audio.system, to: #require(meeting.audioSystemPath))

        // Stop at template selection, before a notes provider would run.
        let processor = MeetingProcessor(
            database: db,
            host: .init(update: { _ in throw CancellationError() }, folder: { _ in nil },
                        reportError: { _ in }),
            transcriptBackups: { _ in directory })
        let legacy = directory.appendingPathComponent("\(meeting.id)-mic-before-bleed-filter-123.json")
        try Data("[]".utf8).write(to: legacy)
        for timed in [false, true] {
            var original = mine
            if !timed { original.words = nil }
            try db.saveSegments([original, theirs])
            _ = await processor.regenerateNotes(
                meetingID: meeting.id, options: .init(templateID: "test"))
            let rows = try db.fetchSegments(meetingID: meeting.id)
            #expect(rows.filter { $0.channel == .mic }.map(\.text) == [timed ? "okay" : mine.text])
            #expect(rows.contains(theirs))
        }
        // Restoring the original text after cleanup is a user edit.
        // Another press of the notes button must not undo it.
        try db.save(mine)
        _ = await processor.regenerateNotes(
            meetingID: meeting.id, options: .init(templateID: "test"))
        #expect(try db.fetchSegments(meetingID: meeting.id).contains(mine))

        // A fresh transcription still gets its own pass and backup.
        #expect(try EchoBleedFilter.apply(
            meetingID: meeting.id, database: db, backupDirectory: directory))
        let rows = try db.fetchSegments(meetingID: meeting.id)
        #expect(rows.filter { $0.channel == .mic }.map(\.text) == ["okay"])
    }

    @Test func applyBacksUpTheOriginalAndRewritesOnlyTheMicChannel() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Bleed", language: "es-ES")
        var mine = segment(.mic, "Hola, hola. ¿Qué tal? ¿Cómo estás tú?", 0, 4)
        var theirs = segment(.system, "Qué tal, cómo estás tú", 1, 4)
        mine.meetingID = meeting.id
        theirs.meetingID = meeting.id
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bleed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let audio = tracks([theirs])
        meeting.audioMicPath = directory.appendingPathComponent("mic.caf").path
        meeting.audioSystemPath = directory.appendingPathComponent("system.caf").path
        try db.save(meeting)
        // An older pass starts at zero as well. Even an identical line
        // from it must survive, and is not part of this pass's backup.
        var earlier = mine
        earlier.id = UUID().uuidString
        try db.saveSegments([earlier, mine, theirs])
        func apply() throws -> Bool {
            try EchoBleedFilter.apply(
                meetingID: meeting.id, database: db, backupDirectory: directory,
                earlierPassIDs: [earlier.id])
        }
        try write(audio.mic, to: #require(meeting.audioMicPath))
        #expect(try !apply())
        try write(audio.system, to: #require(meeting.audioSystemPath))
        #expect(try !EchoBleedFilter.apply(
            meetingID: meeting.id, database: db, backupDirectory: nil, earlierPassIDs: [earlier.id]))
        #expect(try apply())
        #expect(try !apply())

        let after = try db.fetchSegments(meetingID: meeting.id)
        #expect(after.contains(earlier))
        #expect(after.filter { $0.id == mine.id }.map(\.text) == ["Hola, hola."])
        #expect(after.filter { $0.channel == .system } == [theirs])
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".json") }
        #expect(backups.count == 1)
        let backup = try Data(contentsOf: directory.appendingPathComponent(try #require(backups.first)))
        #expect(try JSONDecoder().decode([TranscriptSegment].self, from: backup) == [mine])
    }

    @Test func onlySettledMeetingsMayHaveTheirTranscriptRewritten() {
        #expect(MeetingProcessor.canRewriteTranscript(status: .ready))
        #expect(!MeetingProcessor.canRewriteTranscript(status: .processing))
        #expect(!MeetingProcessor.canRewriteTranscript(status: .recording))
        #expect(!MeetingProcessor.canRewriteTranscript(status: nil))
    }
}
