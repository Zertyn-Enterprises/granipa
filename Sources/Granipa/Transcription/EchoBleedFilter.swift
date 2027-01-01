import Foundation

/// Meetings record the mic without echo cancellation (voice processing pegged a
/// core and hung Record), so with the Mac's speakers on, the other side plays
/// into the mic and the "Me" transcript repeats what the system channel heard.
/// Whole runs of repeated words show that the speakers were on and how late
/// their echo arrives. Whatever keeps step with the others at that delay is
/// removed from the mic, down to the scraps the recognizer cut or misheard.
/// Words only the mic heard — the user's own — stay.
enum EchoBleedFilter {
    static let minRun = 3
    static let maxBridgedGap = 2
    static let windowSeconds = 1.5
    /// Echo comes after its source; word times are interpolated across their
    /// segment, so the mic word may trail the system word by up to this much…
    static let wordToleranceSeconds = 4.0
    /// …and appear to lead it by at most this interpolation slack.
    static let earlySlackSeconds = 1.0
    /// With recognizer word timings, echo trails its source by the acoustic
    /// path plus timestamp jitter; people need longer to repeat what they hear.
    static let preciseLagRange: ClosedRange<Double> = -0.25...0.4
    /// With interpolated times, below this share of mic words the meeting most
    /// likely had no speaker bleed (headphones), and exact repeats are the
    /// user's own read-backs.
    static let minimumBleedShare = 0.25
    /// Loudspeakers bring back most of what the others say however much the
    /// user talks; headphones, only what the user repeats. Judged around each
    /// word, as the user may plug headphones in halfway.
    static let minimumHeardAgainShare = 0.3
    static let heardAgainReach = 50
    /// How far an echoed word strays from the meeting's usual delay.
    static let delayTolerance = 0.35
    /// Both sides often say "yeah" at once: only one right on time is echo.
    static let interjectionTolerance = 0.15
    static let interjections: Set<String> = [
        "si", "no", "vale", "claro", "bueno", "perfecto", "ya", "ok", "okay", "yes", "yeah", "yep",
        "yup", "right", "sure", "uh", "um", "ah", "oh", "eh", "hmm", "mhm", "mmhmm",
    ]
    /// Misheard words in a row inside the others' sentence.
    static let maxGarbledWords = 3
    /// A lone echoed word belongs to the echo it touches this closely.
    static let touchingSeconds = 1.0

    /// One file per rewriting pass, so every pre-filter version survives.
    static func backupFileName(meetingID: String, date: Date = .now) -> String {
        "\(meetingID)-mic-before-bleed-filter-\(Int(date.timeIntervalSince1970 * 1000)).json"
    }

    /// Rewrites the mic channel only after saving the original segments to
    /// the backup directory; without one nothing changes. Segments without
    /// recognizer word timings are matched only when `allowCoarseTiming` —
    /// an explicit user request — since interpolated times can mistake a
    /// read-back for echo. `earlierPassIDs` are segments recorded before this
    /// pass: their times restart at zero too, so they are never compared.
    /// Returns whether the mic transcript was rewritten.
    @discardableResult
    static func apply(
        meetingID: String, database: AppDatabase, backupDirectory: URL?,
        allowCoarseTiming: Bool = false, earlierPassIDs: Set<String> = []
    ) throws -> Bool {
        guard let backupDirectory else { return false }
        let segments = try database.fetchSegments(meetingID: meetingID)
            .filter { !earlierPassIDs.contains($0.id) }
        let mic = segments.filter { $0.channel == .mic }
        let system = segments.filter { $0.channel == .system && $0.isFinal }
        let cleaned = clean(mic: mic, system: system, allowCoarseTiming: allowCoarseTiming)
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
        mic: [TranscriptSegment], system: [TranscriptSegment], allowCoarseTiming: Bool = false
    ) -> [TranscriptSegment] {
        // Every recording pass restarts meeting time at zero; overlapping
        // segments on one channel mean several passes whose times collide.
        guard !hasOverlappingPasses(mic), !hasOverlappingPasses(system) else { return mic }
        // One stream per channel: the recognizer cuts the same speech into
        // different segments on each side.
        let tokens = mic.map(timedTokens)
        let places = tokens.indices.flatMap { segment in
            tokens[segment].indices.map { (segment: segment, token: $0) }
        }.filter {
            let token = tokens[$0.segment][$0.token]
            return !token.word.isEmpty && (token.isPrecise || allowCoarseTiming)
        }
        let mine = places.map { tokens[$0.segment][$0.token] }
        let heard = system.flatMap(timedTokens)
            .filter { !$0.word.isEmpty && ($0.isPrecise || allowCoarseTiming) }
            .sorted { $0.start < $1.start }
        let runs = echoRuns(mine: mine, heard: heard)
        let words = tokens.joined().filter { !$0.word.isEmpty }.count
        let echo = coarseEcho(mine: mine, heard: heard, runs: runs, words: words)
            .union(preciseEcho(mine: mine, heard: heard, runs: runs))
        guard !echo.isEmpty else { return mic }

        var dropped = tokens.map { Array(repeating: false, count: $0.count) }
        for position in echo {
            dropped[places[position].segment][places[position].token] = true
        }
        return zip(mic, dropped).flatMap { segment, mask -> [TranscriptSegment] in
            mask.contains(true) ? keptPieces(of: segment, mask: mask) : [segment]
        }
    }

    /// Each contiguous run of kept tokens becomes a segment whose bounds are
    /// those tokens' interpolated span, so seek and export stay on real speech.
    private static func keptPieces(of segment: TranscriptSegment, mask: [Bool])
        -> [TranscriptSegment]
    {
        let tokens = timedTokens(segment)
        var runs: [[TimedToken]] = []
        var current: [TimedToken] = []
        for (token, dropped) in zip(tokens, mask) {
            if dropped {
                if !current.isEmpty { runs.append(current) }
                current = []
            } else {
                current.append(token)
            }
        }
        if !current.isEmpty { runs.append(current) }
        let kept = runs.filter { $0.contains { !$0.word.isEmpty } }
        return kept.enumerated().map { index, run in
            var piece = segment
            if index > 0 { piece.id = UUID().uuidString }
            piece.text = run.map { String($0.token) }.joined(separator: " ")
            piece.startSeconds = run.first?.start ?? segment.startSeconds
            piece.endSeconds = run.last?.end ?? segment.endSeconds
            if segment.words != nil {
                piece.words = run.map {
                    TranscriptWord(text: String($0.token), start: $0.start, end: $0.end)
                }
            }
            return piece
        }
    }

    private struct TimedToken {
        let token: Substring
        let word: String
        let start: Double
        let end: Double
        /// Recognizer timing rather than an interpolated guess.
        let isPrecise: Bool
        var seconds: Double { (start + end) / 2 }
    }

    private static func timedTokens(_ segment: TranscriptSegment) -> [TimedToken] {
        if let words = segment.words, !words.isEmpty {
            return words.map {
                TimedToken(
                    token: Substring($0.text), word: normalized(Substring($0.text)),
                    start: $0.start, end: $0.end, isPrecise: true)
            }
        }
        let tokens = segment.text.split(whereSeparator: \.isWhitespace)
        let span = max(segment.endSeconds - segment.startSeconds, 0)
        let step = tokens.isEmpty ? 0 : span / Double(tokens.count)
        return tokens.enumerated().map { index, token in
            TimedToken(
                token: token,
                word: normalized(token),
                start: segment.startSeconds + step * Double(index),
                end: segment.startSeconds + step * Double(index + 1),
                isPrecise: false)
        }
    }

    static let passOverlapSeconds = 1.0

    private static func hasOverlappingPasses(_ segments: [TranscriptSegment]) -> Bool {
        let ordered = segments.sorted { $0.startSeconds < $1.startSeconds }
        return zip(ordered, ordered.dropFirst()).contains {
            $1.startSeconds < $0.endSeconds - passOverlapSeconds
        }
    }

    /// Positions of `mine` that are echo, told by the recognizer's timings.
    private static func preciseEcho(
        mine: [TimedToken], heard: [TimedToken], runs: [EchoRun]
    ) -> Set<Int> {
        // Echo sounds while its source does; a run that starts once its
        // first words are over is the user repeating them.
        let echoed = runs.filter { run in
            let (word, source) = (mine[run.mine], heard[run.heard])
            return word.isPrecise && source.isPrecise
                && word.start < heard[run.heard + minRun - 1].start
        }
        guard !echoed.isEmpty else { return [] }
        // Loudspeaker and mic stay put, so echo keeps one delay all meeting.
        let lags = echoed.flatMap { run in
            (0..<run.length).map { mine[run.mine + $0].start - heard[run.heard + $0].start }
        }.sorted()
        let delay = lags[lags.count / 2]

        /// How many of the first `n` words of the others came back.
        var heardAgain = [0]
        let back = Set(echoed.flatMap { $0.heard..<($0.heard + $0.length) })
        for index in heard.indices {
            heardAgain.append(heardAgain[index] + (back.contains(index) ? 1 : 0))
        }
        func speakersWereOn(at index: Int) -> Bool {
            let first = max(0, index - heardAgainReach)
            let end = min(heard.count, index + heardAgainReach + 1)
            return Double(heardAgain[end] - heardAgain[first])
                >= Double(end - first) * minimumHeardAgainShare
        }
        let sources = pairedSources(mine: mine, heard: heard, delay: delay)
            .map { source in source.flatMap { speakersWereOn(at: $0) ? $0 : nil } }

        // Stretches of the others' speech: echoed words and what the
        // recognizer garbled between them.
        var stretches: [Stretch] = []
        for position in mine.indices where sources[position] != nil {
            if let last = stretches.last?.positions.last,
                let garbled = garbledWords(
                    between: last, and: position, sources: sources, mine: mine, heard: heard,
                    delay: delay)
            {
                stretches[stretches.count - 1].positions += garbled + [position]
            } else {
                stretches.append(Stretch(positions: [position]))
            }
        }
        // Two different words in step with the others are no coincidence; a
        // lone one is echo only when it touches such a stretch.
        for index in stretches.indices {
            let exact = Set(
                stretches[index].positions.compactMap { position -> String? in
                    guard let source = sources[position] else { return nil }
                    return mine[position].word == heard[source].word ? mine[position].word : nil
                })
            stretches[index].hasWord = !exact.isSubset(of: interjections)
            stretches[index].isEcho = exact.count >= 2 && stretches[index].hasWord
        }
        func touches(_ one: Stretch, _ other: Stretch) -> Bool {
            guard let end = one.positions.last, let start = other.positions.first else { return false }
            return start == end + 1 && mine[start].start - mine[end].end < touchingSeconds
        }
        for order in [Array(stretches.indices), stretches.indices.reversed()] {
            for (index, next) in zip(order, order.dropFirst())
            where stretches[index].isEcho && stretches[next].hasWord
                && touches(stretches[min(index, next)], stretches[max(index, next)])
            {
                stretches[next].isEcho = true
            }
        }
        return Set(stretches.filter(\.isEcho).flatMap(\.positions))
    }

    private struct Stretch {
        var positions: [Int]
        /// Repeats something more telling than an interjection.
        var hasWord = false
        var isEcho = false
    }

    /// Interpolated times are too loose for anything but whole runs.
    private static func coarseEcho(
        mine: [TimedToken], heard: [TimedToken], runs: [EchoRun], words: Int
    ) -> Set<Int> {
        let repeated = runs.reduce(0) { $0 + $1.length }
        guard Double(repeated) >= Double(words) * minimumBleedShare else { return [] }
        let runs = runs.filter { !mine[$0.mine].isPrecise || !heard[$0.heard].isPrecise }
        var echo = Set(runs.flatMap { $0.mine..<($0.mine + $0.length) })
        for (before, after) in zip(runs, runs.dropFirst())
        where isMisheardGap(before, after, mine: mine, heard: heard) {
            echo.formUnion((before.mine + before.length)..<after.mine)
        }
        return echo
    }

    /// The word of the others each mic word echoes, in order. Each one explains
    /// a single mic word: a second "yeah" next to an echoed one is the user's.
    private static func pairedSources(
        mine: [TimedToken], heard: [TimedToken], delay: Double
    ) -> [Int?] {
        var sources = [Int?](repeating: nil, count: mine.count)
        for matches in [(==), soundsLike] as [(String, String) -> Bool] {
            var limits = [Int](repeating: heard.count, count: mine.count + 1)
            for position in mine.indices.reversed() {
                limits[position] = sources[position] ?? limits[position + 1]
            }
            var previous = -1
            for position in mine.indices {
                if sources[position] == nil, mine[position].isPrecise {
                    let word = mine[position]
                    let tolerance = interjections.contains(word.word)
                        ? interjectionTolerance : delayTolerance
                    func strays(_ index: Int) -> Double {
                        strayFromEcho(word, of: heard[index], delay: delay)
                    }
                    let first = max(
                        previous + 1,
                        heard.partitioningIndex { $0.start >= word.start - delay - windowSeconds })
                    sources[position] = (first..<max(first, limits[position]))
                        .prefix { heard[$0].start <= word.end - delay + delayTolerance }
                        .filter { heard[$0].isPrecise && matches(word.word, heard[$0].word) }
                        .filter {
                            strays($0) <= tolerance
                                && othersSpeak(at: word.start - delay, from: $0, in: heard)
                        }
                        .min { strays($0) < strays($1) }
                }
                previous = sources[position] ?? previous
            }
        }
        return sources
    }

    /// False once the others fell silent after saying the word at `index`: what
    /// the mic hears then is the user repeating it.
    private static func othersSpeak(
        at seconds: Double, from index: Int, in heard: [TimedToken]
    ) -> Bool {
        seconds < heard[index].end
            || heard[(index + 1)...].prefix { $0.start <= seconds }.contains { seconds < $0.end }
    }

    /// The mic words between two echoed ones when none is the user's: inside
    /// one sentence of the others, who were saying something else just then.
    /// An interjection is left out, being how people answer over others.
    private static func garbledWords(
        between first: Int, and next: Int, sources: [Int?], mine: [TimedToken],
        heard: [TimedToken], delay: Double
    ) -> [Int]? {
        guard let from = sources[first], let to = sources[next],
            mine[next].start - mine[first].start < wordToleranceSeconds
        else { return nil }
        let gap = (first + 1)..<next
        if gap.isEmpty { return [] }
        let unexplained = heard[(from + 1)..<to]
        let isEcho = gap.allSatisfy { position in
            let word = mine[position]
            return unexplained.contains {
                $0.start < word.end - delay && word.start - delay < $0.end
            }
        }
        guard gap.count <= maxGarbledWords, isEcho,
            (first..<next).allSatisfy({ !endsSentence(mine[$0]) })
        else { return nil }
        return gap.filter { !interjections.contains(mine[$0].word) }
    }

    private static func endsSentence(_ word: TimedToken) -> Bool {
        word.token.last.map { ".?!…".contains($0) } ?? false
    }

    /// Seconds between a mic word and where the echo of `source` would be. The
    /// recognizer often opens a phrase early, so either end of the word counts.
    private static func strayFromEcho(
        _ word: TimedToken, of source: TimedToken, delay: Double
    ) -> Double {
        min(abs(word.start - delay - source.start), abs(word.end - delay - source.end))
    }

    /// At most one letter in three differs: "post" and "posts".
    private static func soundsLike(_ one: String, _ other: String) -> Bool {
        let longest = max(one.count, other.count)
        return longest >= 3 && editDistance(Array(one), Array(other)) * 3 <= longest
    }

    private static func editDistance(_ one: [Character], _ other: [Character]) -> Int {
        var row = Array(0...other.count)
        for (i, letter) in one.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, match) in other.enumerated() {
                let substitution = diagonal + (letter == match ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
            }
        }
        return row[other.count]
    }

    /// A run of mic tokens starting at `mine` that repeats `heard` from `heard`.
    private struct EchoRun {
        let mine: Int
        let heard: Int
        let length: Int
    }

    private static func echoRuns(mine: [TimedToken], heard: [TimedToken]) -> [EchoRun] {
        var runs: [EchoRun] = []
        var index = 0
        while index < mine.count {
            let run = longestRun(from: index, in: mine, heard: heard)
            if run.length >= minRun {
                runs.append(run)
                index += run.length
            } else {
                index += 1
            }
        }
        return runs
    }

    /// Mic words between two echo runs are misheard echo only when the system
    /// said other words between the runs' sources too, each mic word timed as
    /// an echo of one of them. Back-to-back sources mean the mic words were
    /// inserted, and an untimely word was said in a pause: the user's own.
    private static func isMisheardGap(
        _ before: EchoRun, _ after: EchoRun, mine: [TimedToken], heard: [TimedToken]
    ) -> Bool {
        let gap = (before.mine + before.length)..<after.mine
        let heardStart = before.heard + before.length
        guard (1...maxBridgedGap).contains(gap.count),
            (1...maxBridgedGap).contains(after.heard - heardStart)
        else { return false }
        let sources = heard[heardStart..<after.heard]
        return gap.allSatisfy { position in
            sources.contains { isCausalEcho(mine[position], of: $0) }
        }
    }

    private static func longestRun(from start: Int, in mine: [TimedToken], heard: [TimedToken])
        -> EchoRun
    {
        var best = EchoRun(mine: start, heard: 0, length: 0)
        guard !mine[start].word.isEmpty else { return best }
        let earliest = mine[start].start - wordToleranceSeconds - 1
        let first = heard.partitioningIndex { $0.start >= earliest }
        for offset in first..<heard.count {
            guard heard[offset].start <= mine[start].end + windowSeconds else { break }
            var length = 0
            while start + length < mine.count, offset + length < heard.count,
                mine[start + length].word == heard[offset + length].word,
                isCausalEcho(mine[start + length], of: heard[offset + length])
            {
                length += 1
            }
            if length > best.length { best = EchoRun(mine: start, heard: offset, length: length) }
        }
        return best
    }

    private static func isCausalEcho(_ mine: TimedToken, of heard: TimedToken) -> Bool {
        if mine.isPrecise, heard.isPrecise {
            return preciseLagRange.contains(mine.start - heard.start)
        }
        let lag = mine.seconds - heard.seconds
        return lag >= -earlySlackSeconds && lag <= wordToleranceSeconds
    }

    static func normalized(_ token: Substring) -> String {
        token.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
