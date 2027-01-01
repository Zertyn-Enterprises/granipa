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
    private static let ceiling: Float = 0.5
    /// Louder than the expected echo by this much, it is the user talking.
    private static let echoMargin: Float = 4
    /// Without anyone else to compare with, a normal speaking level.
    private static let usualLevel: Float = -20
    /// Below this the mic has nothing but its own noise.
    private static let silence: Float = -72
    /// The system track is digital: nobody talks under this.
    private static let systemQuiet: Float = -50

    // MARK: - Is the mic quiet?

    /// Nil when the recording is fine as it is, or there is no voice to raise.
    /// Looks at a few hundred moments spread over the meeting, not all of it.
    static func correction(micURL: URL, systemURL: URL?) -> Correction? {
        guard let duration = MeetingWaveform.duration(url: micURL) else { return nil }
        let step = max(1, duration / 600)
        guard let mic = sampledLevels(url: micURL, every: step, lead: 0) else { return nil }
        // The system window starts earlier to cover the room's reverberation.
        let system = systemURL.flatMap { sampledLevels(url: $0, every: step, lead: 0.3) } ?? []
        return correction(mic: mic, system: system)
    }

    static func correction(mic: [Float], system: [Float]) -> Correction? {
        let paired = mic.enumerated().map { index, level in
            (mic: level, system: index < system.count ? system[index] : -120)
        }
        // Exact zeros are padding for a mic that was not delivering, not the
        // background its voice has to stand out from.
        let alone = paired.filter { $0.system < systemQuiet && $0.mic > -110 }
        guard let own = speechLevel(alone.map(\.mic)) else { return nil }
        let others = speechLevel(system) ?? usualLevel
        let gap = others - own
        guard gap > toleratedGap else { return nil }
        let echoes = paired.filter { $0.system > systemQuiet + 15 }.map { $0.mic - $0.system }
        return Correction(
            gain: linear(min(gap - targetGap, maximumGain)),
            echo: echoes.isEmpty ? -120 : echoes.sorted()[echoes.count / 2])
    }

    /// Typical level while someone talks: the median of what stands out from
    /// the background and within reach of the loudest parts, so pauses, steady
    /// noise and stray knocks do not count. Nil when nothing stands out.
    static func speechLevel(_ levels: [Float]) -> Float? {
        let sorted = levels.sorted()
        let audible = sorted.filter { $0 > silence }
        guard audible.count >= 5 else { return nil }
        let background = sorted[sorted.count / 10]
        let loud = audible[Int(Double(audible.count - 1) * 0.95)]
        guard loud > background + 12 else { return nil }
        let speech = audible.filter { $0 > max(loud - 20, background + 8) }
        return speech[speech.count / 2]
    }

    private static func sampledLevels(url: URL, every step: Double, lead: Double) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let window = AVAudioFrameCount(rate * (lead + 0.1))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: window)
        else { return nil }
        var levels: [Float] = []
        while true {
            // Half a second in: the lead never reaches before the start.
            let time = Double(levels.count) * step + 0.5 - lead
            let frame = AVAudioFramePosition(time * rate)
            guard frame + AVAudioFramePosition(window) < file.length else { return levels }
            if Task.isCancelled { return nil }
            file.framePosition = frame
            guard (try? file.read(into: buffer, frameCount: window)) != nil,
                let channels = buffer.floatChannelData
            else { return levels }
            var total: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                var power: Float = 0
                vDSP_measqv(channels[channel], 1, &power, vDSP_Length(buffer.frameLength))
                total += power / Float(buffer.format.channelCount)
            }
            levels.append(10 * log10(total + 1e-12))
        }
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

        /// `hops` may reach outside the file, which is silent there.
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
            while frame < end, (try? file.read(into: buffer)) != nil, buffer.frameLength > 0,
                let channels = buffer.floatChannelData
            {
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

/// Raises one meeting's quiet voice as it plays. Gains are worked out a minute
/// at a time around the playhead, so starting to listen never waits for the
/// whole recording to be read.
final class RaisedVoice: Sendable {
    private static let chunkHops = 60 * QuietMicBoost.hopsPerSecond
    /// More than every window `gains` looks through, so chunks join seamlessly.
    private static let margin = QuietMicBoost.hopsPerSecond

    private let micURL: URL
    private let systemURL: URL?
    private let correction: QuietMicBoost.Correction
    private let chunks = Mutex<[Int: [Float]]>([:])

    /// Nil when the meeting sounds fine as it was recorded.
    init?(micURL: URL, systemURL: URL?) {
        guard let correction = QuietMicBoost.correction(micURL: micURL, systemURL: systemURL)
        else { return nil }
        self.micURL = micURL
        self.systemURL = systemURL
        self.correction = correction
    }

    /// Makes sure the gains from `time` on are there. The player asks for
    /// audio a little ahead of what is heard.
    func prepare(at time: TimeInterval, ahead: TimeInterval = 5) {
        let hops = Double(QuietMicBoost.hopsPerSecond)
        for chunk in (Int(time * hops) / Self.chunkHops)...(Int((time + ahead) * hops) / Self.chunkHops)
        where chunks.withLock({ $0[chunk] == nil }) {
            let first = chunk * Self.chunkHops
            let range = (first - Self.margin)..<(first + Self.chunkHops + Self.margin)
            let gains = QuietMicBoost.gains(
                mic: .init(url: micURL, hops: range), system: .init(url: systemURL, hops: range),
                correction: correction)
            // One more than the chunk: the last hop ramps towards the next.
            let kept = Array(gains[Self.margin...(Self.margin + Self.chunkHops)])
            chunks.withLock { $0[chunk] = kept }
        }
    }

    /// Multiplies samples that play from `time` on.
    func raise(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, time: Double, rate: Double) {
        let chunks = chunks.withLock { $0 }
        let hopFrames = rate / Double(QuietMicBoost.hopsPerSecond)
        let start = max(0, time) * rate
        var done = 0
        while done < frames {
            let position = (start + Double(done)) / hopFrames
            let hop = Int(position)
            let left = (Double(hop + 1) - position) * hopFrames
            let count = min(frames - done, max(1, Int(left.rounded(.up))))
            defer { done += count }
            guard let gains = chunks[hop / Self.chunkHops] else { continue }
            let from = gains[hop % Self.chunkHops]
            let to = gains[hop % Self.chunkHops + 1]
            for buffer in buffers {
                let channels = Int(buffer.mNumberChannels)
                guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for channel in 0..<channels {
                    var gain = from + (to - from) * Float(position - Double(hop))
                    var step = (to - from) / Float(hopFrames)
                    let first = samples + done * channels + channel
                    vDSP_vrampmul(first, channels, &gain, &step, first, channels, vDSP_Length(count))
                }
            }
        }
    }

    // MARK: - Inside the player

    func audioMix(for track: AVCompositionTrack) -> AVAudioMix? {
        guard let tap = makeTap() else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    /// What one tap keeps between callbacks, which the system serializes.
    private final class TapStorage {
        let voice: RaisedVoice
        /// 0 while the samples are not in the one format `raise` handles.
        var rate = 0.0
        init(voice: RaisedVoice) { self.voice = voice }
    }

    private func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(TapStorage(voice: self)).toOpaque(),
            init: { _, storage, storageOut in storageOut.pointee = storage },
            finalize: { tap in
                Unmanaged<TapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let storage = Unmanaged<TapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue()
                let isFloat = format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0
                    && format.pointee.mBitsPerChannel == 32
                storage.rate = isFloat ? format.pointee.mSampleRate : 0
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange()
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, frames, buffers, flagsOut, &range, framesOut)
                let storage = Unmanaged<TapStorage>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue()
                guard status == noErr, storage.rate > 0, range.start.isNumeric else { return }
                storage.voice.raise(
                    UnsafeMutableAudioBufferListPointer(buffers), frames: framesOut.pointee,
                    time: range.start.seconds, rate: storage.rate)
            })
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        return status == noErr ? tap : nil
    }
}
