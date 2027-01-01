import AVFoundation
import Foundation
import Testing

@testable import Granipa

/// Invented meetings: the others talk in seconds 0–1 of every four, the user
/// in second 2, and the microphone also hears the others faintly.
private enum InventedMeeting {
    static let sampleRate = 8_000.0
    static let seconds = 40

    static func write(
        to url: URL, seconds: Int = seconds, _ amplitude: (_ second: Int) -> Float
    ) throws {
        let format = try #require(
            AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let frames = seconds * Int(sampleRate)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let samples = try #require(buffer.floatChannelData)[0]
        for frame in 0..<frames {
            samples[frame] = amplitude(frame / Int(sampleRate))
                * sin(2 * Float.pi * 300 * Float(frame) / Float(sampleRate))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        file.close()
    }

    static func composition(
        of url: URL
    ) async throws -> (AVMutableComposition, AVMutableCompositionTrack) {
        let asset = AVURLAsset(url: url)
        let source = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let composition = AVMutableComposition()
        let track = try #require(
            composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try track.insertTimeRange(try await source.load(.timeRange), of: source, at: .zero)
        return (composition, track)
    }

    /// What the player sends to the speakers from the mic track.
    static func played(mic: URL, system: URL) async throws -> [Float]? {
        guard let voice = await RaisedVoice(micURL: mic, systemURL: system) else { return nil }
        let (composition, track) = try await composition(of: mic)
        await voice.prepare(at: 0, ahead: composition.duration.seconds)
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: [track],
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            ])
        let mix = voice.audioMix(for: track)
        #expect(mix != nil)
        output.audioMix = mix
        reader.add(output)
        #expect(reader.startReading())
        var samples: [Float] = []
        while let block = output.copyNextSampleBuffer()?.dataBuffer {
            var part = [Float](repeating: 0, count: block.dataLength / 4)
            _ = part.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            samples += part
        }
        #expect(reader.status == .completed)
        return samples
    }

    /// Loudest sample of the middle half of one second.
    static func peak(_ samples: [Float], second: Int) -> Float {
        let start = Int((Double(second) + 0.25) * sampleRate)
        return samples[start..<(start + Int(sampleRate / 2))].map(abs).max() ?? 0
    }

    /// Echo of the others, the voice, and the hiss of an empty room.
    static func mic(voice: Float, _ second: Int) -> Float {
        second % 4 < 2 ? 0.004 : second % 4 == 2 ? voice : 0.0001
    }

    static func others(_ second: Int) -> Float { second % 4 < 2 ? 0.5 : 0 }
}

@Suite struct QuietMicBoostTests {
    private let directory: URL
    private var mic: URL { directory.appendingPathComponent("mic.caf") }
    private var system: URL { directory.appendingPathComponent("system.caf") }

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-quiet-mic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    private func decibels(_ ratio: Float) -> Float { 20 * log10(ratio) }

    @Test func aQuietVoiceIsRaisedNextToTheOthersWithoutTheirEcho() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        // Second 38 is a knock on the desk, second 35 is silence.
        try InventedMeeting.write(to: mic) { second in
            if second == 38 { return 0.2 }
            if second == 35 { return 0 }
            return InventedMeeting.mic(voice: 0.005, second)
        }
        let original = try Data(contentsOf: mic)

        let heard = try #require(try await InventedMeeting.played(mic: mic, system: system))

        #expect(abs(heard.count - InventedMeeting.seconds * Int(InventedMeeting.sampleRate)) < 100)
        // It was 40 dB below the others.
        for second in [2, 6, 30] {
            let gap = decibels(0.5 / InventedMeeting.peak(heard, second: second))
            #expect(gap > 0 && gap <= 10)
        }
        // The others' echo stays where it was, silence stays silent and the
        // knock does not distort.
        #expect(InventedMeeting.peak(heard, second: 9) < 0.005)
        #expect(InventedMeeting.peak(heard, second: 35) < 0.0001)
        #expect((heard.map(abs).max() ?? 1) <= 0.51)
        #expect(try Data(contentsOf: mic) == original)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
                == ["mic.caf", "system.caf"])
    }

    @Test func aNormalMicAndASilentOnePlayUntouched() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        let untouched: [(Int) -> Float] = [
            { InventedMeeting.mic(voice: 0.3, $0) },
            { _ in 0 },
            // Only the others' echo: there is no voice to raise.
            { InventedMeeting.mic(voice: 0.0001, $0) },
            // A steady fan is not a voice either, however audible.
            { _ in 0.005 },
        ]
        for amplitude in untouched {
            try InventedMeeting.write(to: mic, amplitude)
            #expect(await RaisedVoice(micURL: mic, systemURL: system) == nil)
        }
    }

    @Test func levelsAreReadByTimeAtAnySampleRate() throws {
        defer { cleanUp() }
        // 11 025 Hz: a hop is 110.25 samples.
        try TestMeetingAudio.writeTone(to: mic, seconds: 30, sampleRate: 11_025, amplitude: 0.4)
        let levels = QuietMicBoost.Envelope(url: mic, hops: -50..<3_050)
        #expect(levels.powers.count == 3_100)
        #expect(levels.powers[49] == 0 && levels.peaks[49] == 0)
        #expect(levels.powers[50..<3_050].allSatisfy { abs($0 - 0.08) < 0.02 })
        #expect(levels.powers[3_050...].allSatisfy { $0 == 0 })
        let missing = QuietMicBoost.Envelope(url: nil, hops: 0..<10)
        #expect(missing.powers == [Float](repeating: 0, count: 10))
    }

    @Test func talkingOverTheOthersIsRaisedToo() {
        let echo: Float = 1e-6
        let hops = 400
        var mic = [Float](repeating: echo, count: hops)
        for hop in 200..<300 { mic[hop] = echo * 20 }
        var others = [Float](repeating: 0.4, count: hops)
        // The others nearly fill the scale here, so the voice gives way.
        for hop in 260..<300 { others[hop] = 0.95 }
        let peaks = mic.map { sqrt(2 * $0) }
        let gains = QuietMicBoost.gains(
            mic: .init(powers: mic, peaks: peaks),
            system: .init(powers: [Float](repeating: 0.1, count: hops), peaks: others),
            correction: .init(gain: 30, echo: -50))
        #expect(gains[100] == 1)
        #expect(abs(gains[230] - 30) < 0.1)
        #expect(gains[280] > 1 && gains[280] * peaks[280] + 0.95 <= 1.001)
        #expect(gains[350] == 1)
    }

    /// The player gives the time of the samples to within a few hundredths.
    @Test func aKnockOutOfItsTimeDoesNotDistort() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        try InventedMeeting.write(to: mic) { InventedMeeting.mic(voice: 0.005, $0) }
        let voice = try #require(await RaisedVoice(micURL: mic, systemURL: system))
        await voice.prepare(at: 0, ahead: 10)
        for speed in [1, 1.5, 2] {
            var samples = [Float](repeating: 0.005, count: 2_048)
            for frame in 900..<1_100 { samples[frame] = -0.3 }
            samples.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(bytes.count),
                        mData: bytes.baseAddress))
                voice.raise(
                    UnsafeMutableAudioBufferListPointer(&list), frames: 2_048, time: 2.5,
                    duration: speed * 2_048 / 48_000)
            }
            #expect((samples.map(abs).max() ?? 1) <= 0.501)
            // The voice around it is still raised.
            #expect(samples[0] > 0.15 && samples[2_047] > 0.15)
        }
    }

    @Test func nothingIsKeptWhenThePlayerCannotRaiseTheVoice() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        try InventedMeeting.write(to: mic) { InventedMeeting.mic(voice: 0.005, $0) }
        let (_, track) = try await InventedMeeting.composition(of: mic)
        var voice = await RaisedVoice(micURL: mic, systemURL: system)
        weak let kept = voice
        // Neither before nor after the effects: the system refuses.
        #expect(try #require(voice).audioMix(for: track, flags: 0) == nil)
        voice = nil
        #expect(kept == nil)
    }

#if DEBUG
    @Test func workStoppedHalfwayOpensNothingElse() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, seconds: 600, InventedMeeting.others)
        try InventedMeeting.write(to: mic, seconds: 600) { InventedMeeting.mic(voice: 0.005, $0) }
        let voice = try #require(await RaisedVoice(micURL: mic, systemURL: system))
        func opened() -> Int { QuietMicBoost.timesOpenedForTesting(mic) }
        let before = opened()
        let work = Task { await voice.prepare(at: 0, ahead: 599) }
        while opened() < before + 3 { await Task.yield() }
        work.cancel()
        let whenStopped = opened()
        await work.value
        // The one being opened at that very moment may finish.
        #expect(opened() <= whenStopped + 1)
        #expect(opened() < before + 60)
        await voice.prepare(at: 0, ahead: 599)
        #expect(opened() >= before + 60)
    }

    @Test @MainActor func stoppingRightAfterPlayingOpensNothing() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        try InventedMeeting.write(to: mic) { InventedMeeting.mic(voice: 0.005, $0) }
        let other = directory.appendingPathComponent("other.caf")
        try InventedMeeting.write(to: other) { InventedMeeting.mic(voice: 0.005, $0) }
        let player = MeetingPlaybackController()
        func opened() -> [Int] { [mic, system, other].map(QuietMicBoost.timesOpenedForTesting) }

        let stops: [(Comment, () -> Void)] = [
            ("paused", { player.pause() }),
            ("stopped", { player.stopAndRelease() }),
            ("another source", { player.selectSource(.mic) }),
            ("another meeting", { player.load(micPath: other.path, systemPath: system.path) }),
        ]
        for (name, stop) in stops {
            player.load(micPath: mic.path, systemPath: system.path)
            try await waitUntilReady(player)
            player.play()
            stop()
            try await Task.sleep(for: .milliseconds(300))
            #expect(opened() == [0, 0, 0], name)
        }

        // The same meeting, left to play, does open them.
        try await playForAWhile(player)
        #expect(opened()[0] == 0 && opened()[1] > 0 && opened()[2] > 0)
        player.stopAndRelease()
    }

    @Test @MainActor func nothingKeepsWorkingAfterStoppingOrChangingMeeting() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, seconds: 600, InventedMeeting.others)
        try InventedMeeting.write(to: mic, seconds: 600) { InventedMeeting.mic(voice: 0.005, $0) }
        let other = directory.appendingPathComponent("other.caf")
        try InventedMeeting.write(to: other) { InventedMeeting.mic(voice: 0.3, $0) }
        let player = MeetingPlaybackController()

        func expectSilence(_ when: Comment) async throws {
            #expect(!player.isWorkingForTesting, when)
            // What was being opened when it was cancelled may finish.
            try await Task.sleep(for: .milliseconds(100))
            let opened = QuietMicBoost.timesOpenedForTesting(mic)
            try await Task.sleep(for: .milliseconds(300))
            #expect(QuietMicBoost.timesOpenedForTesting(mic) == opened, when)
            #expect(!player.isWorkingForTesting, when)
            #expect(!player.isPlayerRunningForTesting, when)
        }

        player.load(micPath: mic.path, systemPath: system.path)
        try await waitUntilReady(player)
        try await Task.sleep(for: .milliseconds(200))
        #expect(QuietMicBoost.timesOpenedForTesting(mic) == 0)
        try await expectSilence("just opened")

        // Stopped while it still looks for a voice to raise, and then playing.
        player.play()
        try await Task.sleep(for: .milliseconds(5))
        player.pause()
        try await expectSilence("paused before the sound")
        try await playForAWhile(player)
        #expect(player.isWorkingForTesting && player.raisesVoiceForTesting)
        player.pause()
        try await expectSilence("paused")

        for change in ["stopped", "another meeting"] {
            player.load(micPath: mic.path, systemPath: system.path)
            try await waitUntilReady(player)
            try await playForAWhile(player)
            weak let voice = player.raisedVoiceForTesting
            #expect(voice != nil)
            if change == "stopped" {
                player.stopAndRelease()
            } else {
                player.load(micPath: other.path, systemPath: system.path)
                try await waitUntilReady(player)
                #expect(QuietMicBoost.timesOpenedForTesting(other) == 0)
            }
            try await expectSilence("\(change)")
            for _ in 0..<200 where voice != nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(voice == nil, "\(change)")
        }

        // A meeting that sounds fine is looked at once, and never again.
        try await playForAWhile(player)
        let opened = QuietMicBoost.timesOpenedForTesting(other)
        #expect(opened > 0 && !player.raisesVoiceForTesting)
        try await Task.sleep(for: .milliseconds(300))
        #expect(QuietMicBoost.timesOpenedForTesting(other) == opened)
        player.stopAndRelease()
    }

    @MainActor private func waitUntilReady(_ player: MeetingPlaybackController) async throws {
        for _ in 0..<400 where player.state != .ready {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(player.state == .ready)
    }

    @MainActor private func playForAWhile(_ player: MeetingPlaybackController) async throws {
        let start = player.currentTime
        player.play()
        for _ in 0..<300 {
            if player.currentTime > start + 0.1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test @MainActor func theFirstPlayAlreadyHasTheVoiceRaised() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        try InventedMeeting.write(to: mic) { InventedMeeting.mic(voice: 0.005, $0) }
        let player = MeetingPlaybackController()
        player.load(micPath: mic.path, systemPath: system.path)
        try await waitUntilReady(player)
        // Opening a meeting to read it does not look at its audio.
        #expect(!player.raisesVoiceForTesting)
        player.seek(to: 10)
        try await playForAWhile(player)
        #expect(player.state == .playing && player.currentTime > 10)
        #expect(player.raisesVoiceForTesting)

        player.seek(to: 20)
        #expect(player.currentTime == 20)
        player.seek(to: 25)
        for _ in 0..<300 where player.currentTime <= 25 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(player.currentTime > 25 && player.currentTime < 30)

        player.selectSource(.system)
        try await waitUntilReady(player)
        #expect(player.currentTime > 25)
        try await playForAWhile(player)
        #expect(!player.raisesVoiceForTesting)
        player.selectSource(.mic)
        try await waitUntilReady(player)
        try await playForAWhile(player)
        #expect(player.raisesVoiceForTesting)
        player.stopAndRelease()
    }

    @Test @MainActor func pausingBeforeTheSoundStartsKeepsItSilent() async throws {
        defer { cleanUp() }
        try InventedMeeting.write(to: system, InventedMeeting.others)
        try InventedMeeting.write(to: mic) { InventedMeeting.mic(voice: 0.3, $0) }
        let player = MeetingPlaybackController()
        player.load(micPath: mic.path, systemPath: system.path)
        try await waitUntilReady(player)
        player.play()
        player.pause()
        try await Task.sleep(for: .milliseconds(500))
        #expect(player.state == .paused)
        #expect(!player.isPlayerRunningForTesting)
        try await playForAWhile(player)
        #expect(player.state == .playing)
        #expect(!player.raisesVoiceForTesting)
        player.stopAndRelease()
    }
#endif
}
