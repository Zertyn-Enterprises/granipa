import AVFoundation
import Accelerate
import Synchronization

/// Some microphones record a meeting 30–40 dB below everyone else. This finds
/// those recordings and raises the user's voice next to the others' while the
/// meeting plays; the recording is never touched and nothing is written.
///
/// Through loudspeakers such a mic also hears the other people about as loudly
/// as the user, so raising all of it would play everyone twice: only the
/// stretches that are not explained by the system track are raised.
enum QuietMicBoost {
    struct Correction: Equatable {
        /// Linear gain for the user's voice.
        let gain: Float
        /// How loud the system track comes back through the mic, in dB.
        let echo: Float
    }

    /// Closer than this to the others, a recording plays untouched.
    static let toleratedGap: Float = 10
    /// A raised voice stays this far under the others.
    private static let targetGap: Float = 3
    private static let maximumGain: Float = 45
    /// Peak ceiling of a raised voice; leaves the other track room in the mix.
    fileprivate static let ceiling: Float = 0.5
    /// Louder than the expected echo by this much, it is the user talking.
    private static let echoMargin: Float = 4
    /// Without anyone else to compare with, a normal speaking level.
    private static let usualLevel: Float = -20
    /// Below this the mic has nothing but its own noise.
    private static let silence: Float = -72
    /// Under this there is no sound at all, only zeros.
    private static let zero: Float = -110
    /// The system track is digital: nobody talks under this.
    private static let systemQuiet: Float = -50

    // MARK: - Is the mic quiet?

    /// Nil when the recording is fine as it is, or there is no voice to raise.
    /// Looks at a few hundred moments spread over the meeting, not all of it.
    @concurrent
    static func correction(micURL: URL, systemURL: URL?) async -> Correction? {
        guard let duration = MeetingWaveform.duration(url: micURL) else { return nil }
        // In a short recording a few brief sentences fit between two looks a
        // second apart, so before giving up it is looked at more closely.
        for step in duration < 600 ? [1, max(0.23, duration / 600)] : [duration / 600] {
            async let mic = sampledLevels(url: micURL, every: step, lead: 0)
            // The system window starts earlier to cover the room's reverberation.
            async let system = sampledLevels(url: systemURL, every: step, lead: 0.3)
            let found = correction(mic: await mic, system: await system)
            guard !Task.isCancelled else { return nil }
            if let found { return found }
        }
        return nil
    }

    static func correction(mic: [Float], system: [Float]) -> Correction? {
        let moments = mic.enumerated().map { index, level in
            (mic: level, system: index < system.count ? system[index] : -120)
        }
        let alone = moments.filter { $0.system < systemQuiet }.map(\.mic)
        let together = moments.filter { $0.system > systemQuiet + 15 }
        // Zeros say nothing about how loud the voice, the noise or the echo are.
        let sounds = alone.filter { $0 > zero }
        let echoes = together.filter { $0.mic > zero }
        var own = speechLevel(sounds)
        if own == nil, sounds.count + echoes.count < alone.count + together.count,
            takesTurns(alone: alone, together: together.map(\.mic))
        {
            own = speechLevel(sounds, background: -120)
        }
        guard let own else { return nil }
        let others = speechLevel(system) ?? usualLevel
        let gap = others - own
        guard gap > toleratedGap else { return nil }
        let echo = echoes.map { $0.mic - $0.system }.sorted()
        return Correction(
            gain: linear(min(gap - targetGap, maximumGain)),
            echo: echo.isEmpty ? -120 : echo[echo.count / 2])
    }

    /// Some microphones give nothing but zeros between phrases, so there is no
    /// background for a voice to stand out from. What tells it from a steady
    /// noise with some stretches missing is that noise does not care who is
    /// talking: a voice fades, or goes, while the others talk.
    private static func takesTurns(alone: [Float], together: [Float]) -> Bool {
        func presence(_ levels: [Float]) -> (share: Float, level: Float) {
            let sounds = levels.filter { $0 > zero }.sorted()
            guard !sounds.isEmpty else { return (0, -120) }
            return (Float(sounds.count) / Float(levels.count), sounds[sounds.count / 2])
        }
        guard !together.isEmpty else { return false }
        let (own, others) = (presence(alone), presence(together))
        return own.share > others.share * 1.5 || own.level > others.level + 1
    }

    /// Typical level while someone talks: the median of what stands out from
    /// the background and within reach of the loudest parts, so pauses, steady
    /// noise and stray knocks do not count. Nil when nothing stands out.
    static func speechLevel(_ levels: [Float], background known: Float? = nil) -> Float? {
        let sorted = levels.sorted()
        let audible = sorted.filter { $0 > silence }
        guard audible.count >= 5 else { return nil }
        let background = known ?? sorted[sorted.count / 10]
        let loud = audible[Int(Double(audible.count - 1) * 0.95)]
        guard loud > background + 12 else { return nil }
        let speech = audible.filter { $0 > max(loud - 20, background + 8) }
        return speech[speech.count / 2]
    }

    /// Jumping around a compressed file is slow, so several readers share it.
    @concurrent
    private static func sampledLevels(url: URL?, every step: Double, lead: Double) async -> [Float] {
        guard let url, let duration = MeetingWaveform.duration(url: url) else { return [] }
        let readers = 4
        let share = Int(duration / step) / readers + 1
        return await withTaskGroup(of: (Int, [Float]).self) { group in
            for reader in 0..<readers {
                let moments = (reader * share)..<((reader + 1) * share)
                group.addTask {
                    (reader, sampledLevels(url: url, moments: moments, every: step, lead: lead))
                }
            }
            var parts = [[Float]](repeating: [], count: readers)
            for await (reader, levels) in group { parts[reader] = levels }
            // A part cut short is where the recording ends.
            let whole = parts.prefix { $0.count == share }.count
            return Array(parts.prefix(whole + 1).joined())
        }
    }

    private static func sampledLevels(
        url: URL, moments: Range<Int>, every step: Double, lead: Double
    ) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let rate = file.processingFormat.sampleRate
        let window = AVAudioFrameCount(rate * (lead + 0.1))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: window)
        else { return [] }
        var levels: [Float] = []
        for moment in moments {
            // Half a second in: the lead never reaches before the start.
            let frame = AVAudioFramePosition((Double(moment) * step + 0.5 - lead) * rate)
            guard !Task.isCancelled, frame + AVAudioFramePosition(window) < file.length
            else { break }
            noteReadForTesting(url)
            file.framePosition = frame
            guard (try? file.read(into: buffer, frameCount: window)) != nil,
                let channels = buffer.floatChannelData
            else { break }
            var total: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                var power: Float = 0
                vDSP_measqv(channels[channel], 1, &power, vDSP_Length(buffer.frameLength))
                total += power / Float(buffer.format.channelCount)
            }
            levels.append(10 * log10(total + 1e-12))
        }
        return levels
    }

#if DEBUG
    private static let reads = Mutex<[URL: Int]>([:])
    /// How many times a recording has been read to work on its volume.
    static func readsForTesting(of url: URL) -> Int { reads.withLock { $0[url] ?? 0 } }
#endif

    private static func noteReadForTesting(_ url: URL) {
#if DEBUG
        reads.withLock { $0[url, default: 0] += 1 }
#endif
    }

    // MARK: - Gains

    /// Gains are decided this many times per second.
    static let hopsPerSecond = 100

    /// Mean power and loudest sample of each hop.
    struct Envelope {
        var powers: [Float]
        var peaks: [Float]

        init(powers: [Float], peaks: [Float]) {
            self.powers = powers
            self.peaks = peaks
        }

        /// `hops` may reach outside the file, which is silent there. Left
        /// unfinished when the task is cancelled.
        init(url: URL?, hops: Range<Int>) {
            powers = [Float](repeating: 0, count: hops.count)
            peaks = powers
            guard let url, let file = try? AVAudioFile(forReading: url),
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: 32_768)
            else { return }
            let rate = Int(file.processingFormat.sampleRate)
            let channelCount = Int(file.processingFormat.channelCount)
            // A hop is not a whole number of samples at every rate: limits
            // are worked out from the start so they never drift.
            func firstFrame(_ hop: Int) -> Int { hop * rate / hopsPerSecond }
            var frame = firstFrame(max(0, hops.lowerBound))
            let end = min(Int(file.length), firstFrame(hops.upperBound))
            var hop = max(0, hops.lowerBound)
            guard frame < end else { return }
            file.framePosition = AVAudioFramePosition(frame)
            while frame < end, !Task.isCancelled, (try? file.read(into: buffer)) != nil,
                buffer.frameLength > 0, let channels = buffer.floatChannelData
            {
                noteReadForTesting(url)
                var offset = 0
                while offset < Int(buffer.frameLength), frame < end {
                    while frame >= firstFrame(hop + 1) { hop += 1 }
                    let count = min(firstFrame(hop + 1) - frame, Int(buffer.frameLength) - offset)
                    let index = hop - hops.lowerBound
                    let length = firstFrame(hop + 1) - firstFrame(hop)
                    for channel in 0..<channelCount {
                        var energy: Float = 0
                        var peak: Float = 0
                        vDSP_svesq(channels[channel] + offset, 1, &energy, vDSP_Length(count))
                        vDSP_maxmgv(channels[channel] + offset, 1, &peak, vDSP_Length(count))
                        powers[index] += energy / Float(length * channelCount)
                        peaks[index] = max(peaks[index], peak)
                    }
                    frame += count
                    offset += count
                }
            }
        }
    }

    /// One gain per hop boundary. The gain between two boundaries never
    /// exceeds what the loudest sample around it allows, so nothing clips.
    static func gains(mic: Envelope, system: Envelope, correction: Correction) -> [Float] {
        guard !mic.powers.isEmpty else { return [1] }
        // 110 ms is about a syllable; the system side also covers the delay
        // and reverberation of the loudspeakers.
        let voice = movingAverage(mic.powers, radius: 5)
        let others = movingMaximum(movingAverage(system.powers, radius: 5), before: 30, after: 10)
        let echoPower = power(correction.echo + echoMargin)
        var own = [Float](repeating: 0, count: mic.powers.count)
        for index in own.indices {
            let heard = index < others.count ? others[index] : 0
            let isOwn = heard < power(systemQuiet) || voice[index] > heard * echoPower
            own[index] = isOwn ? 1 : 0
        }
        // Keep word onsets and endings next to what was recognised as voice.
        own = movingMaximum(own, before: 20, after: 20)
        let allowed = own.indices.map { index -> Float in
            let wanted = own[index] > 0 ? correction.gain : 1
            guard mic.peaks[index] > 0 else { return wanted }
            // Both tracks sound together: a raised voice only takes the room
            // the others leave, and is never lowered.
            let room = 1 - (index < system.peaks.count ? system.peaks[index] : 0)
            return min(wanted, max(1, min(ceiling, room) / mic.peaks[index]))
        }
        let radius = 4
        let floor = movingMaximum(allowed.map { -$0 }, before: radius + 1, after: radius + 1)
            .map { -$0 }
        return movingAverage(floor, radius: radius)
    }

    // MARK: - Arithmetic

    private static func linear(_ decibels: Float) -> Float { pow(10, decibels / 20) }
    private static func power(_ decibels: Float) -> Float { pow(10, decibels / 10) }

    /// Running totals on purpose: a sliding sum was miscompiled by Swift 6.3.2
    /// in release builds, where no test runs, and saturated everything.
    private static func movingAverage(_ values: [Float], radius: Int) -> [Float] {
        var sums: [Double] = [0]
        sums.reserveCapacity(values.count + 1)
        for value in values { sums.append(sums[sums.count - 1] + Double(value)) }
        return values.indices.map { index in
            let start = max(0, index - radius)
            let end = min(values.count, index + radius + 1)
            return Float(max(0, sums[end] - sums[start]) / Double(end - start))
        }
    }

    private static func movingMaximum(_ values: [Float], before: Int, after: Int) -> [Float] {
        values.indices.map { index in
            values[max(0, index - before)...min(values.count - 1, index + after)].max() ?? 0
        }
    }
}

/// Raises one meeting's quiet voice as it plays. Gains are worked out a few
/// seconds at a time around the playhead, so starting to listen and jumping
/// never wait for the rest of the recording to be read.
final class RaisedVoice: Sendable {
    private static let chunkHops = 10 * QuietMicBoost.hopsPerSecond
    /// More than every window `gains` looks through, so chunks join seamlessly.
    private static let margin = QuietMicBoost.hopsPerSecond

    private let micURL: URL
    private let systemURL: URL?
    private let correction: QuietMicBoost.Correction
    private let chunks = Mutex<[Int: [Float]]>([:])

    /// Nil when the meeting sounds fine as it was recorded.
    init?(micURL: URL, systemURL: URL?) async {
        guard let correction = await QuietMicBoost.correction(micURL: micURL, systemURL: systemURL)
        else { return nil }
        self.micURL = micURL
        self.systemURL = systemURL
        self.correction = correction
    }

    /// Makes sure the gains from `time` on are there. The player asks for
    /// audio a little ahead of what is heard. Stops when the task is cancelled.
    @concurrent
    func prepare(at time: TimeInterval, ahead: TimeInterval = 5) async {
        let hops = Double(QuietMicBoost.hopsPerSecond)
        for chunk in (Int(time * hops) / Self.chunkHops)...(Int((time + ahead) * hops) / Self.chunkHops)
        where chunks.withLock({ $0[chunk] == nil }) {
            let first = chunk * Self.chunkHops
            let range = (first - Self.margin)..<(first + Self.chunkHops + Self.margin)
            async let mic = QuietMicBoost.Envelope(url: micURL, hops: range)
            async let system = QuietMicBoost.Envelope(url: systemURL, hops: range)
            let gains = QuietMicBoost.gains(
                mic: await mic, system: await system, correction: correction)
            guard !Task.isCancelled else { return }
            // One more than the chunk: the last hop ramps towards the next.
            let kept = Array(gains[Self.margin...(Self.margin + Self.chunkHops)])
            chunks.withLock { $0[chunk] = kept }
        }
    }

    /// Multiplies samples that play `duration` seconds of the meeting from
    /// `time` on: more than they last when it is played faster.
    ///
    /// The player only knows that time to within 20 ms, twice as much at
    /// double speed, so a knock can arrive a little before or after its own
    /// gain: what is actually in the samples has the last word.
    func raise(
        _ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, time: Double, duration: Double
    ) {
        guard frames > 0 else { return }
        let chunks = chunks.withLock { $0 }
        let start = max(0, time) * Double(QuietMicBoost.hopsPerSecond)
        let hopsPerFrame = max(0, duration) * Double(QuietMicBoost.hopsPerSecond) / Double(frames)
        let step = Int(min(Double(frames), max(1, 0.5 / hopsPerFrame)))

        func gain(_ frame: Int) -> Float {
            let position = start + Double(frame) * hopsPerFrame
            let hop = Int(position)
            guard let gains = chunks[hop / Self.chunkHops] else { return 1 }
            let from = gains[hop % Self.chunkHops]
            let to = gains[hop % Self.chunkHops + 1]
            return from + (to - from) * Float(position - Double(hop))
        }
        func forEachChannel(_ body: (UnsafeMutablePointer<Float>, vDSP_Stride) -> Void) {
            for buffer in buffers {
                guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels)
                for channel in 0..<channels { body(samples + channel, channels) }
            }
        }
        func limit(_ frame: Int) -> Float {
            guard frame < frames else { return .infinity }
            var loudest: Float = 0
            forEachChannel { samples, stride in
                var peak: Float = 0
                vDSP_maxmgv(
                    samples + frame * stride, stride, &peak, vDSP_Length(min(step, frames - frame)))
                loudest = max(loudest, peak)
            }
            return max(1, QuietMicBoost.ceiling / loudest)
        }

        var allowed = limit(0)
        var from = min(gain(0), allowed)
        for frame in stride(from: 0, to: frames, by: step) {
            let count = min(step, frames - frame)
            let next = limit(frame + count)
            let to = min(gain(frame + count), allowed, next)
            forEachChannel { samples, stride in
                var gain = from
                var slope = (to - from) / Float(count)
                let first = samples + frame * stride
                vDSP_vrampmul(first, stride, &gain, &slope, first, stride, vDSP_Length(count))
            }
            (from, allowed) = (to, next)
        }
    }

    // MARK: - Inside the player

    func audioMix(
        for track: AVCompositionTrack,
        // Before the effects, the player takes 0.3–0.5 s more to start and to
        // jump every time.
        flags: MTAudioProcessingTapCreationFlags = kMTAudioProcessingTapCreationFlag_PostEffects
    ) -> AVAudioMix? {
        guard let tap = makeTap(flags: flags) else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// What one tap keeps between callbacks, which the system serializes.
    private final class TapStorage {
        let voice: RaisedVoice
        /// Whether the samples are in the one format `raise` handles.
        var isFloat = false
        init(voice: RaisedVoice) { self.voice = voice }
    }

    private func makeTap(flags: MTAudioProcessingTapCreationFlags) -> MTAudioProcessingTap? {
        let storage = TapStorage(voice: self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(storage).toOpaque(),
            // The tap keeps its storage only once it exists: when it cannot be
            // created, nothing would ever call `finalize` to let it go.
            init: { _, storage, storageOut in
                guard let storage else { return }
                _ = Unmanaged<TapStorage>.fromOpaque(storage).retain()
                storageOut.pointee = storage
            },
            finalize: { tap in
                Unmanaged<TapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let storage = Unmanaged<TapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue()
                storage.isFloat = format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0
                    && format.pointee.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange()
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, frames, buffers, flagsOut, &range, framesOut)
                let storage = Unmanaged<TapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue()
                guard status == noErr, storage.isFloat, range.start.isNumeric,
                    range.duration.isNumeric
                else { return }
                storage.voice.raise(
                    UnsafeMutableAudioBufferListPointer(buffers), frames: framesOut.pointee,
                    time: range.start.seconds, duration: range.duration.seconds)
            })
        var tap: MTAudioProcessingTap?
        let status = withExtendedLifetime(storage) {
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, flags, &tap)
        }
        return status == noErr ? tap : nil
    }
}
