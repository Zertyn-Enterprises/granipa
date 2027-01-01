import Foundation

/// Meetings record the mic without echo cancellation (voice processing pegged a
/// core and hung Record), so with the Mac's speakers on, the other side plays
/// into the mic and the "Me" transcript repeats what the system channel heard.
/// Only remove words whose sound follows the loudspeakers too: a short reply
/// or a read-back can match the text exactly. Most are present in both
/// transcripts; the word or two left between them may be a misheard one.
enum EchoBleedFilter {
    /// Recognizer times are not sample-accurate. Once we know the actual
    /// speaker delay, also require the words to agree within 400 ms of it.
    private static let wordLag = -0.25...0.8
    private static let timingSlack = 0.4
    /// Short answers can sound and read like the words they were said over, so
    /// a leftover with one of these always stays.
    private static let replies: Set<String> = [
        "si", "no", "vale", "claro", "bueno", "bien", "ya", "ok", "okay", "okey", "perfecto",
        "genial", "exacto", "correcto", "listo", "dale", "acuerdo", "supuesto", "gracias",
        "perdon", "hola", "adios", "aja", "mhm", "mmhmm", "uhhuh", "hmm", "ah", "eh",
        "yes", "yeah", "yep", "yup", "nope", "right", "sure", "fine", "good", "great", "cool",
        "nice", "perfect", "exactly", "correct", "course", "agree", "thank", "thanks", "sorry",
        "please", "hi", "hello", "bye", "oh", "uh", "um",
    ]

    private static func audioBackupPrefix(_ meetingID: String) -> String {
        "\(meetingID)-mic-before-bleed-filter-audio-"
    }

    /// One file per rewriting pass, so every pre-filter version survives.
    static func backupFileName(meetingID: String, date: Date = .now) -> String {
        "\(audioBackupPrefix(meetingID))\(Int(date.timeIntervalSince1970 * 1000)).json"
    }

    /// Rewrites the mic channel only after saving the original segments to
    /// the backup directory. Earlier recordings also start at zero and
    /// must never be compared with the current recording.
    @discardableResult
    static func apply(
        meetingID: String, database: AppDatabase, backupDirectory: URL?,
        earlierPassIDs: Set<String> = [], regeneratingNotes: Bool = false
    ) throws -> Bool {
        guard let backupDirectory, let meeting = try database.fetchMeeting(id: meetingID),
            let micPath = meeting.audioMicPath, let systemPath = meeting.audioSystemPath
        else { return false }
        // A second pass would measure a different echo on the shorter
        // fragments it left behind. Only fresh transcriptions can run again.
        // Old text-only backups don't count as an audio pass.
        if regeneratingNotes {
            let names = try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)
            guard !names.contains(where: { $0.hasPrefix(audioBackupPrefix(meetingID)) })
            else { return false }
        }
        let segments = try database.fetchSegments(meetingID: meetingID)
            .filter { !earlierPassIDs.contains($0.id) }
        let mic = segments.filter { $0.channel == .mic }
        let system = segments.filter { $0.channel == .system && $0.isFinal }
        let cleaned = clean(mic: mic, system: system) {
            SpeakerEcho(micURL: URL(fileURLWithPath: micPath), systemURL: URL(fileURLWithPath: systemPath))
        }
        guard cleaned != mic else { return false }
        let backup = backupDirectory.appendingPathComponent(backupFileName(meetingID: meetingID))
        try JSONEncoder().encode(mic).write(to: backup, options: .atomic)
        guard try database.replaceSegments(mic, with: cleaned) else {
            // Another pass or an edit changed these rows since the fetch.
            try? FileManager.default.removeItem(at: backup)
            return false
        }
        return true
    }

    /// Deleting a meeting must not leave its transcript behind; a failure is
    /// thrown so the caller can keep the meeting and let the user retry.
    static func removeBackups(meetingID: String, from backupDirectory: URL?) throws {
        guard let backupDirectory,
            FileManager.default.fileExists(atPath: backupDirectory.path)
        else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: backupDirectory.path)
        for name in names where name.hasPrefix("\(meetingID)-mic-before-bleed-filter") {
            try FileManager.default.removeItem(at: backupDirectory.appendingPathComponent(name))
        }
    }

    /// A delete that ran while a pass was in flight removed the backups
    /// before the pass wrote its own; this drops that orphan afterwards.
    static func removeOrphanedBackups(
        meetingID: String, database: AppDatabase, backupDirectory: URL?
    ) throws {
        guard try database.fetchMeeting(id: meetingID) == nil else { return }
        try removeBackups(meetingID: meetingID, from: backupDirectory)
    }

    static func clean(
        mic: [TranscriptSegment], system: [TranscriptSegment], audio: () -> SpeakerEcho?
    ) -> [TranscriptSegment] {
        guard !mic.isEmpty, !system.isEmpty,
            !hasOverlappingPasses(mic), !hasOverlappingPasses(system)
        else { return mic }

        // Don't decode two recordings unless there are words to check.
        let timeline = TranscriptTimeline(system)
        lazy var sound = audio()
        return mic.flatMap { segment -> [TranscriptSegment] in
            guard segment.isFinal, let words = segment.words, words.count >= 2 else { return [segment] }
            let nearby = timeline.candidates(
                from: segment.startSeconds - wordLag.upperBound,
                through: segment.endSeconds - wordLag.lowerBound)
            let heard = nearby.flatMap { $0.words ?? [] }
            let tokens = words.map { normalized($0.text) }
            let sources = heard.map { normalized($0.text) }
            let candidates = words.indices.map { index in
                heard.indices.filter {
                    !tokens[index].isEmpty && sources[$0] == tokens[index]
                        && wordLag.contains(words[index].start - heard[$0].start)
                }
            }
            let matches = words.indices.filter { !candidates[$0].isEmpty }
            guard Set(matches.map { tokens[$0] }).count >= 2,
                let sound, let echo = sound.match(for: segment)
            else { return [segment] }

            // Match in order, never using the same source twice. Unmatched
            // words stay for now, even inside a long run of echoes.
            var next = 0
            var drop = Set<Int>()
            var used = Set<Int>()
            for index in matches {
                let word = words[index]
                let expected = word.start - echo.delay
                guard let source = candidates[index].drop(while: { $0 < next }).min(by: {
                    abs(heard[$0].start - expected) < abs(heard[$1].start - expected)
                }), abs(heard[source].start - expected) <= timingSlack,
                    sound.isEcho(word, matching: echo)
                else { continue }
                drop.insert(index)
                used.insert(source)
                next = source + 1
            }
            guard Set(drop.map { tokens[$0] }).count >= 2 else { return [segment] }

            // A word or two left over from the cut is usually echo that the
            // recognizer misheard. Drop it only if it also reads like what the
            // other side was saying, leaving out the words already matched:
            // anything else could be the user talking over them.
            func isLeftover(_ run: Range<Int>) -> Bool {
                guard run.count <= 2, run.allSatisfy({
                    !replies.contains(tokens[$0]) && sound.isEcho(words[$0], matching: echo)
                }) else { return false }
                let start = words[run.lowerBound].start - echo.delay - 0.1
                let end = words[run.upperBound - 1].end - echo.delay + 0.1
                let said = heard.indices.filter {
                    !used.contains($0) && heard[$0].start < end && heard[$0].end > start
                }.map { sources[$0] }
                return resembles(tokens[run].joined(), anyRunOf: said)
            }
            let runs = words.indices.split(whereSeparator: drop.contains)
                .filter { !isLeftover($0.startIndex..<$0.endIndex) }
            return runs.enumerated().map { index, run in
                var piece = segment
                if index > 0 { piece.id = UUID().uuidString }
                let kept = run.map { words[$0] }
                piece.words = kept
                piece.text = kept.map(\.text).joined(separator: " ")
                piece.startSeconds = kept.first?.start ?? segment.startSeconds
                piece.endSeconds = kept.last?.end ?? segment.endSeconds
                return piece
            }
        }
    }

    /// Whether at least half of the letters agree with some consecutive words:
    /// the recognizer also splits and joins the words it mishears.
    private static func resembles(_ text: String, anyRunOf words: [String]) -> Bool {
        words.indices.contains { first in
            (first..<words.count).contains { last in
                let other = words[first...last].joined()
                return editDistance(text, other) * 2 <= max(text.count, other.count)
            }
        }
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let replaced = diagonal + (x == y ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(replaced, diagonal + 1, row[j] + 1)
            }
        }
        return row[b.count]
    }

    private static func normalized(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static let passOverlapSeconds = 1.0

    private static func hasOverlappingPasses(_ segments: [TranscriptSegment]) -> Bool {
        let ordered = segments.sorted { $0.startSeconds < $1.startSeconds }
        return zip(ordered, ordered.dropFirst()).contains {
            $1.startSeconds < $0.endSeconds - passOverlapSeconds
        }
    }
}
