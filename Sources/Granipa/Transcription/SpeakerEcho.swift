import Foundation

/// A loudspeaker leaves a delayed, quieter copy of the changes in volume
/// of the system track. Look for that copy near each phrase: the user can
/// switch microphones, change the volume or put on headphones mid-meeting.
struct SpeakerEcho {
    private static let rate = QuietMicBoost.hopsPerSecond
    private static let quiet = QuietMicBoost.power(QuietMicBoost.systemQuiet)
    private static let active = QuietMicBoost.power(QuietMicBoost.systemQuiet + 10)
    private static let loud = QuietMicBoost.power(QuietMicBoost.systemQuiet + 15)
    private static let minimumSamples = rate / 10
    // Reflections can double the amplitude of a syllable. More than
    // that above the typical return could be a voice talking over it.
    private static let margin = QuietMicBoost.power(6)
    private static let silence = QuietMicBoost.power(QuietMicBoost.silence)
    private let micSpeech: [Float]
    private let systemSpeech: [Float]
    private let mic: [Float]
    private let system: [Float]

    init?(micURL: URL, systemURL: URL) {
        guard let micLength = QuietMicBoost.duration(micURL),
            let systemLength = QuietMicBoost.duration(systemURL)
        else { return nil }
        let count = Int(min(micLength, systemLength) * Double(Self.rate))
        guard count > 0 else { return nil }
        self.init(
            mic: QuietMicBoost.Envelope(url: micURL, hops: 0..<count).powers,
            system: QuietMicBoost.Envelope(url: systemURL, hops: 0..<count).powers)
    }

    init(mic: [Float], system: [Float]) {
        self.mic = mic
        self.system = system
        micSpeech = QuietMicBoost.movingAverage(mic, radius: 5)
        systemSpeech = QuietMicBoost.movingAverage(system, radius: 5)
    }

    struct Match {
        fileprivate let lag: Int
        fileprivate let ratio: Float
        var delay: Double { Double(lag) / Double(rate) }
    }

    private func span(_ start: Double, _ end: Double, padding: Int = 0) -> Range<Int>? {
        let count = min(mic.count, system.count)
        guard start >= 0, end > start, end <= Double(count) / Double(Self.rate) else { return nil }
        let first = Int((start * Double(Self.rate)).rounded())
        let last = Int((end * Double(Self.rate)).rounded())
        guard first < last else { return nil }
        return max(0, first - padding)..<min(count, last + padding)
    }

    /// The best alignment within the same 300 ms that playback allows
    /// for the speaker path. Unrelated voices must not set the delay.
    func match(for segment: TranscriptSegment) -> Match? {
        guard let phrase = span(segment.startSeconds, segment.endSeconds, padding: 20),
            let nearby = span(segment.startSeconds, segment.endSeconds, padding: 3 * Self.rate)
        else { return nil }

        // Include neighbouring syllables to avoid fitting an accidental
        // resemblance between two short replies.
        let scores = (0...30).map { correlation(nearby, lag: $0) }
        guard let lag = scores.indices.max(by: { scores[$0] < scores[$1] }),
            lag > 0, correlation(phrase, lag: lag) > 0.5
        else { return nil }

        // As in QuietMicBoost, estimate the usual return from loud moments.
        let ratios = nearby.compactMap { i -> Float? in
            guard i >= lag, system[i - lag] > Self.loud else { return nil }
            return mic[i] / system[i - lag]
        }.sorted()
        guard ratios.count >= Self.minimumSamples else { return nil }
        let ratio = ratios[ratios.count / 2]
        guard ratio > 0, ratio < 1 else { return nil }
        return Match(lag: lag, ratio: ratio)
    }

    func isEcho(_ word: TranscriptWord, matching match: Match) -> Bool {
        guard let exact = span(word.start, word.end), exact.lowerBound >= match.lag,
            let syllable = span(word.start, word.end, padding: 15),
            correlation(syllable, lag: match.lag) > 0.3
        else { return false }

        // Check the word itself, without its neighbours. Even a very short
        // reply in a pause between two loud echoes must survive.
        let source = (exact.lowerBound - match.lag)..<(exact.upperBound - match.lag)
        let heard = system[source].reduce(0, +)
        let recorded = mic[exact].reduce(0, +)
        let count = Float(exact.count)
        guard system[exact].reduce(0, +) > Self.quiet * count,
            heard > Self.loud * count, recorded > Self.silence * count,
            recorded <= heard * match.ratio * Self.margin
        else { return false }

        // A recognizer can stretch one word across a pause. Keep it if
        // even one 110 ms syllable inside it stands out by 10 dB, allowing
        // 100 ms of reverberation and 20 ms of alignment error.
        for i in exact.dropFirst(5).dropLast(5) where micSpeech[i] > Self.silence {
            let at = i - match.lag
            let peak = systemSpeech[max(0, at - 10)...(at + 2)].max() ?? 0
            if micSpeech[i] > peak * match.ratio * 10 { return false }
        }
        return true
    }

    /// Pearson correlation of the two loudness contours. Compress amplitude
    /// (square root of RMS) so a single loud peak can't decide the whole match.
    private func correlation(_ range: Range<Int>, lag: Int) -> Double {
        var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        // Shared silence before and after two independent voices would
        // otherwise make even unrelated words said in unison look alike.
        var n = 0.0
        for i in range where i >= lag && system[i - lag] > Self.active {
            n += 1
            let a = sqrt(sqrt(Double(mic[i])))
            let b = sqrt(sqrt(Double(system[i - lag])))
            x += a
            y += b
            xx += a * a
            yy += b * b
            xy += a * b
        }
        guard n >= Double(Self.minimumSamples) else { return 0 }
        let varianceX = n * xx - x * x
        let varianceY = n * yy - y * y
        guard varianceX > 1e-6 * x * x, varianceY > 1e-6 * y * y else { return 0 }
        return (n * xy - x * y) / sqrt(varianceX * varianceY)
    }
}
