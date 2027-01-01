import Foundation
import GRDB
import Testing

@testable import Granipa

@Suite struct EchoBleedFilterTests {
    private func segment(
        _ channel: AudioChannel, _ text: String, _ start: Double, _ end: Double
    ) -> TranscriptSegment {
        TranscriptSegment.new(
            meetingID: "m", channel: channel, speaker: channel == .mic ? "Me" : "Them",
            text: text, startSeconds: start, endSeconds: end, isFinal: true)
    }

    @Test func removesSpeakerBleedAndKeepsTheUsersWords() {
        let mic = [segment(.mic, "Hola, hola. ¿Qué tal? ¿Cómo estás tú?", 0, 4)]
        let system = [segment(.system, "Qué tal, cómo estás tú", 1, 4)]
        let cleaned = EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true)
        #expect(cleaned.map(\.text) == ["Hola, hola."])
        // Bounds follow the kept words: 2 of 7 interpolated tokens over 0–4 s.
        #expect(cleaned.first?.startSeconds == 0)
        #expect(abs((cleaned.first?.endSeconds ?? 0) - 8.0 / 7.0) < 0.001)
    }

    @Test func theOtherSideRepeatingTheUserLaterIsNotBleed() {
        let mic = [segment(.mic, "we should go now", 3, 5)]
        let system = [segment(.system, "we should go now", 5.5, 7.5)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true) == mic)
    }

    @Test func anImmediateRepeatByTheOtherSideIsNotBleed() {
        // Back to back: the user at 3–5 s, the other side echoing the words at 5–7 s.
        let mic = [segment(.mic, "vale perfecto lo cerramos", 3, 5)]
        let system = [segment(.system, "vale perfecto lo cerramos", 5, 7)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true) == mic)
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
        let other = directory.appendingPathComponent(
            EchoBleedFilter.backupFileName(meetingID: "kept"))
        for url in [first, second, other] { try Data("[]".utf8).write(to: url) }

        try EchoBleedFilter.removeBackups(meetingID: "gone", from: directory)

        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: second.path))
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
        let mic = [segment(.mic, "te comparto pantalla ahora mismo", 10, 13)]
        let system = [segment(.system, "Vale, te comparto pantalla ahora mismo.", 9.5, 13)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system) == mic)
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
        #expect(EchoBleedFilter.clean(mic: mic, system: system) == mic)
    }

    @Test func wordTimedEchoIsRemoved() {
        // Speaker bleed: each system word reappears in the mic ~0.15 s later.
        let system = [timedSegment(.system, [("lo", 1.0), ("enviamos", 1.3), ("el", 1.6), ("lunes", 1.9)])]
        let mic = [timedSegment(.mic, [("vale", 0.2), ("lo", 1.15), ("enviamos", 1.45), ("el", 1.75), ("lunes", 2.05)])]
        let cleaned = EchoBleedFilter.clean(mic: mic, system: system)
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
        let cleaned = EchoBleedFilter.clean(mic: mic, system: system)
        #expect(cleaned.map(\.text) == ["lo enviamos el lunes"])
    }

    /// Someone speaking at an even pace, each word filling its time.
    private func speech(
        _ channel: AudioChannel, _ text: String, at start: Double, pace: Double = 0.3
    ) -> TranscriptSegment {
        let words = text.split(separator: " ").enumerated().map { index, word in
            (String(word), start + pace * Double(index))
        }
        return timedSegment(channel, words, wordSeconds: pace)
    }

    /// Sentences of the other side, each with its echo 0.1 s later in the mic.
    private func loudspeakers(
        _ sentences: [(text: String, at: Double)]
    ) -> (mic: [TranscriptSegment], system: [TranscriptSegment]) {
        (sentences.map { speech(.mic, $0.text, at: $0.at + 0.1) },
         sentences.map { speech(.system, $0.text, at: $0.at) })
    }

    private func cleanedTexts(
        mic: [TranscriptSegment], system: [TranscriptSegment]
    ) -> [String] {
        EchoBleedFilter.clean(
            mic: mic.sorted { $0.startSeconds < $1.startSeconds }, system: system
        ).map(\.text)
    }

    @Test func echoIsRemovedHoweverMuchMoreTheUserTalks() {
        let own = (0..<40).map { turn in
            speech(.mic, "yo sigo contando mi parte del viaje número \(turn)", at: 100 + 5 * Double(turn))
        }
        let (echo, system) = loudspeakers([
            ("cuándo salimos hacia la costa", 10), ("quién lleva las mochilas grandes", 20),
            ("dónde dormimos la primera noche", 30),
        ])
        #expect(cleanedTexts(mic: echo + own, system: system) == own.map(\.text))
    }

    @Test func scrapsOfEchoCutAndMisheardByTheRecognizerGoToo() {
        let (echo, system) = loudspeakers([
            ("cuándo salimos hacia la costa", 10), ("quién lleva las mochilas grandes", 20),
        ])
        // The same sentence in the mic: cut in three, "tiendas" heard as
        // "tienda", "de campaña" as "el campo da" and a lone word at the end.
        let source = speech(.system, "compramos tiendas de campaña antes del viernes", at: 40)
        let scraps = [
            timedSegment(.mic, [("compramos", 40.1), ("tienda", 40.4)]),
            timedSegment(
                .mic,
                [("el", 40.7), ("campo", 40.85), ("da", 41.0), ("antes", 41.3), ("del", 41.6)],
                wordSeconds: 0.15),
            timedSegment(.mic, [("viernes", 41.9)]),
        ]
        #expect(cleanedTexts(mic: echo + scraps, system: system + [source]).isEmpty)
    }

    @Test func whatTheUserRepeatsAloudStaysNextToItsEcho() {
        let (echo, system) = loudspeakers([
            ("cuándo salimos hacia la costa", 10), ("quién lleva las mochilas grandes", 20),
            ("cuesta veinte mil euros al año", 40), ("apunta la calle del molino viejo", 60),
        ])
        let own = [
            // Once the other has finished, and half a second behind them.
            speech(.mic, "¿Veinte mil euros al año?", at: 42.2),
            speech(.mic, "calle del molino viejo", at: 61.2),
        ]
        // Each repetition shares the mic with the echo of what it repeats.
        #expect(cleanedTexts(mic: echo + own, system: system) == own.map(\.text))
    }

    @Test func aSecondYesNextToAnEchoedOneStays() {
        let (_, system) = loudspeakers([("salimos el lunes temprano vale", 10), ("llevo yo las mochilas", 12.4)])
        let mic = [
            speech(.mic, "salimos el lunes temprano vale vale", at: 10.1),
            speech(.mic, "llevo yo las mochilas", at: 12.5),
        ]
        #expect(cleanedTexts(mic: mic, system: system) == ["vale"])
    }

    @Test func aQuestionSlippedBetweenTwoSentencesOfTheOthersStays() {
        let (_, system) = loudspeakers([
            ("ayer perdimos el último autobús.", 10), ("Volvimos andando a casa", 11.8),
        ])
        let mic = [
            speech(.mic, "ayer perdimos el último autobús. ¿Cuál? Volvimos andando a casa", at: 10.1)
        ]
        #expect(cleanedTexts(mic: mic, system: system) == ["¿Cuál?"])
    }

    @Test func aHeadphoneMeetingIsLeftExactlyAsItWas() {
        let system = (0..<40).map { turn in
            speech(.system, "ellos explican su parte del viaje número \(turn)", at: 10 * Double(turn))
        }
        var mic = (0..<40).map { turn in
            speech(.mic, "entendido, sigo yo con lo mío", at: 10 * Double(turn) + 4)
        }
        // Read-backs, and a phrase that happens to be said in unison.
        mic.append(speech(.mic, "su parte del viaje número 3", at: 32.6))
        mic.append(speech(.mic, "parte del viaje", at: 71.0))
        mic.sort { $0.startSeconds < $1.startSeconds }
        #expect(EchoBleedFilter.clean(mic: mic, system: system) == mic)
    }

    @Test func aWordSlippedIntoAShortPauseOfTheOthersStays() {
        for pause in [0.2, 0.3, 0.4, 0.5] {
            let resumes = 40.9 + pause
            let system = [
                speech(.system, "apunta que compramos", at: 40),
                speech(.system, "tiendas antes del viernes", at: resumes),
            ]
            let mic = [
                speech(.mic, "apunta que compramos", at: 40.1),
                speech(.mic, "mañana", at: 41, pace: pause - 0.02),
                speech(.mic, "tiendas antes del viernes", at: resumes + 0.1),
            ]
            #expect(cleanedTexts(mic: mic, system: system) == ["mañana"])
        }
    }

    @Test func twoWordsRepeatedOnceTheOtherIsDoneStay() {
        let (echo, others) = loudspeakers([
            ("cuándo salimos hacia la costa", 10), ("quién lleva las mochilas grandes", 20),
        ])
        for (pace, silence) in [(0.1, 0.1), (0.15, 0.1), (0.2, 0.05), (0.3, 0.05)] {
            // The mic only caught the repetition, not the echo of the question.
            let question = speech(.system, "el lunes", at: 40, pace: pace)
            let answer = speech(.mic, "el lunes", at: 40 + 2 * pace + silence, pace: pace)
            #expect(
                cleanedTexts(mic: echo + [answer], system: others + [question]) == ["el lunes"])
        }
    }

    @Test func repeatingSeveralPhrasesWithHeadphonesIsNotEcho() {
        let phrases = [
            "salimos el viernes", "llevamos tres tiendas", "cenamos en ruta", "volvemos el domingo",
        ]
        for (pace, silence) in [(0.1, 0.0), (0.15, 0.1), (0.2, 0.1), (0.3, 0.0)] {
            let system = phrases.enumerated().map { turn, phrase in
                speech(.system, phrase, at: 10 * Double(turn), pace: pace)
            }
            let mic = phrases.enumerated().map { turn, phrase in
                speech(.mic, phrase, at: 10 * Double(turn) + 3 * pace + silence, pace: pace)
            }
            #expect(EchoBleedFilter.clean(mic: mic, system: system) == mic)
        }
    }

    @Test func pluggingHeadphonesInHalfwayEndsTheCleaning() {
        let sentences = (0..<60).map { turn in
            speech(.system, "turno \(turn) cuentan otra parte\(turn) del viaje\(turn)", at: 10 * Double(turn))
        }
        let echo = (0..<30).map { turn in
            speech(
                .mic, "turno \(turn) cuentan otra parte\(turn) del viaje\(turn)",
                at: 10 * Double(turn) + 0.1)
        }
        // Said in unison, long after the speakers went quiet.
        let own = speech(.mic, "cuentan otra parte55", at: 550.7)
        #expect(cleanedTexts(mic: echo + [own], system: sentences) == ["cuentan otra parte55"])
    }

    @Test func userWordsOnBothSidesOfBleedBecomeTwoTimedSegments() {
        let mic = [segment(.mic, "primero yo uno dos tres cuatro luego yo", 0, 8)]
        let system = [segment(.system, "uno dos tres cuatro", 2, 6)]
        let cleaned = EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true)
        #expect(cleaned.map(\.text) == ["primero yo", "luego yo"])
        #expect(cleaned.map(\.startSeconds) == [0, 6])
        #expect(cleaned.map(\.endSeconds) == [2, 8])
        #expect(cleaned.first?.id == mic.first?.id)
        #expect(Set(cleaned.map(\.id)).count == 2)
    }

    @Test func dropsASegmentThatIsOnlyBleed() {
        let mic = [segment(.mic, "te comparto pantalla ahora mismo", 10, 13)]
        let system = [segment(.system, "Vale, te comparto pantalla ahora mismo.", 9.5, 13)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true).isEmpty)
    }

    @Test func sameWordsAtAnotherTimeAreNotBleed() {
        let mic = [segment(.mic, "te comparto pantalla ahora mismo", 10, 13)]
        let system = [segment(.system, "te comparto pantalla ahora mismo", 60, 63)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true) == mic)
    }

    @Test func shortCoincidencesStay() {
        let mic = [segment(.mic, "Sí, vale.", 5, 6)]
        let system = [segment(.system, "sí vale", 5, 6)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true) == mic)
    }

    @Test func misheardWordsBetweenBleedRunsGoToo() {
        let mic = [segment(.mic, "uno dos tres cuatro equis cinco seis siete", 0, 5)]
        let system = [segment(.system, "uno dos tres cuatro ye cinco seis siete", 0, 5)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true).isEmpty)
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
        #expect(EchoBleedFilter.clean(mic: mic, system: system).map(\.text) == ["no"])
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
        #expect(EchoBleedFilter.clean(mic: mic, system: system).map(\.text) == ["vaya no"])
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
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true) == mic)
    }

    @Test func wordsFarApartInsideALongSystemSegmentAreNotBleed() {
        let mic = [segment(.mic, "revisamos los números del trimestre", 2, 5)]
        let long = Array(repeating: "bla", count: 50).joined(separator: " ")
            + " revisamos los números del trimestre"
        let system = [segment(.system, long, 0, 60)]
        #expect(EchoBleedFilter.clean(mic: mic, system: system, allowCoarseTiming: true) == mic)
    }

    @Test func applyBacksUpTheOriginalAndRewritesOnlyTheMicChannel() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Bleed", language: "es-ES")
        try db.save(meeting)
        let mine = TranscriptSegment.new(
            meetingID: meeting.id, channel: .mic, speaker: "Me",
            text: "Hola, hola. ¿Qué tal? ¿Cómo estás tú?", startSeconds: 0, endSeconds: 4,
            isFinal: true)
        let theirs = TranscriptSegment.new(
            meetingID: meeting.id, channel: .system, speaker: "Them",
            text: "Qué tal, cómo estás tú", startSeconds: 1, endSeconds: 4, isFinal: true)
        try db.save(mine)
        try db.save(theirs)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bleed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(
            try EchoBleedFilter.apply(
                meetingID: meeting.id, database: db, backupDirectory: directory,
                allowCoarseTiming: true))
        #expect(
            !(try EchoBleedFilter.apply(
                meetingID: meeting.id, database: db, backupDirectory: directory,
                allowCoarseTiming: true)))

        let after = try db.fetchSegments(meetingID: meeting.id)
        #expect(after.filter { $0.channel == .mic }.map(\.text) == ["Hola, hola."])
        #expect(after.filter { $0.channel == .system } == [theirs])
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(backups.count == 1)
        let backup = try Data(contentsOf: directory.appendingPathComponent(try #require(backups.first)))
        #expect(try JSONDecoder().decode([TranscriptSegment].self, from: backup) == [mine])
    }

    @Test func applyLeavesEarlierRecordingPassesAlone() throws {
        // Pass 1 had only the user's speech; pass 2, restarting at 0 s, has the
        // other side saying the same words at the same relative time.
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Two passes", language: "es-ES")
        try db.save(meeting)
        var earlier = timedSegment(.mic, [("lo", 0.15), ("enviamos", 0.45), ("el", 0.75), ("lunes", 1.05)])
        earlier.meetingID = meeting.id
        var theirs = timedSegment(.system, [("lo", 0.0), ("enviamos", 0.3), ("el", 0.6), ("lunes", 0.9)])
        theirs.meetingID = meeting.id
        try db.save(earlier)
        try db.save(theirs)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bleed-pass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try EchoBleedFilter.apply(
            meetingID: meeting.id, database: db, backupDirectory: directory,
            earlierPassIDs: [earlier.id])

        #expect(try db.fetchSegments(meetingID: meeting.id).filter { $0.channel == .mic } == [earlier])
    }

    @Test func applyWithoutABackupLocationChangesNothing() throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let meeting = Meeting.new(title: "Bleed", language: "es-ES")
        try db.save(meeting)
        let mine = TranscriptSegment.new(
            meetingID: meeting.id, channel: .mic, speaker: "Me",
            text: "te comparto pantalla ahora mismo", startSeconds: 0, endSeconds: 3,
            isFinal: true)
        try db.save(mine)
        try db.save(
            TranscriptSegment.new(
                meetingID: meeting.id, channel: .system, speaker: "Them",
                text: "te comparto pantalla ahora mismo", startSeconds: 0, endSeconds: 3,
                isFinal: true))

        try EchoBleedFilter.apply(meetingID: meeting.id, database: db, backupDirectory: nil)

        #expect(try db.fetchSegments(meetingID: meeting.id).filter { $0.channel == .mic } == [mine])
    }

    @Test func onlySettledMeetingsMayHaveTheirTranscriptRewritten() {
        // While recording or processing, finals are still being saved and the
        // pipeline rewrites the transcript itself.
        #expect(MeetingProcessor.canRewriteTranscript(status: .ready))
        #expect(!MeetingProcessor.canRewriteTranscript(status: .processing))
        #expect(!MeetingProcessor.canRewriteTranscript(status: .recording))
        #expect(!MeetingProcessor.canRewriteTranscript(status: nil))
    }
}
