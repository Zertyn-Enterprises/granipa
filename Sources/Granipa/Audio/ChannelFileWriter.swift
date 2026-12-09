import AVFoundation
import Synchronization
import os

// One channel's m4a. Everything except audioFramesWritten is confined to the
// owning session's writer queue. The file keeps the format of its first
// buffer for the whole meeting; later buffers in another format (input device
// switch, system tap rebuilt at another rate) are converted into it, because
// AVAudioFile.write accepts a same-channel-count buffer at another sample rate
// and silently shrinks the timeline. Gaps (restarts, stalled routes, silence
// on the system tap) are padded with silence so file time == meeting time.
final class ChannelFileWriter {
    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "session")
    private static let maxSilenceChunkFrames: AVAudioFrameCount = 16_384
    /// Cap single-gap padding to 12 hours to defend against corrupt timestamps.
    private static let maxGapSeconds: Double = 12 * 3600
    /// Standard MPEG-4 AAC sample rates accepted by Apple's CoreAudio encoder.
    private static let aacSampleRates: [Double] = [
        8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000,
    ]

    private let url: URL
    private let bitRate: Int
    private let maxChannels: AVAudioChannelCount
    private var file: AVAudioFile?
    private var isClosed = false
    private var framesWritten: AVAudioFramePosition = 0
    private let converter = BufferConverter()
    private var silenceBuffer: AVAudioPCMBuffer?
    private var padSeconds: Double = 0
    // Opening fails the same way for the same format; retry only on a new one.
    private var failedOpenFormat: AVAudioFormat?
    private var writeFailureCount = 0
    private var triedFallbackReopen = false
    private let audioFrames = Mutex<AVAudioFramePosition>(0)

    /// Captured-audio frames (not silence padding) written so far, across file
    /// recreations. Safe to read from any thread.
    var audioFramesWritten: AVAudioFramePosition { audioFrames.withLock { $0 } }

    init(url: URL, bitRate: Int, maxChannels: AVAudioChannelCount = 2) {
        self.url = url
        self.bitRate = bitRate
        self.maxChannels = max(1, min(maxChannels, 2))
    }

    /// Maps hardware input formats (e.g. MacBook 3-ch 96 kHz mic arrays, USB
    /// 192 kHz interfaces, Bluetooth 16/24 kHz HFP) to a reliable MPEG-4 AAC
    /// sample rate and channel count while preserving standard rates <= 48 kHz.
    static func normalizedAACFormat(
        for format: AVAudioFormat, maxChannels: AVAudioChannelCount
    ) -> (sampleRate: Double, channels: AVAudioChannelCount) {
        let clampedChannels = max(1, min(format.channelCount, max(1, min(maxChannels, 2))))
        let raw = format.sampleRate
        let rate: Double
        if !raw.isFinite || raw <= 0 {
            rate = 48_000
        } else if raw > 48_000 {
            rate = raw.truncatingRemainder(dividingBy: 44_100) == 0 ? 44_100 : 48_000
        } else if let exact = aacSampleRates.first(where: { abs($0 - raw) < 1 }) {
            rate = exact
        } else {
            rate = aacSampleRates.min { abs($0 - raw) < abs($1 - raw) } ?? 48_000
        }
        return (rate, clampedChannels)
    }

    func write(_ buffer: AVAudioPCMBuffer, startSeconds: Double?) {
        // Buffers still in flight after close() must not reopen and truncate the file.
        guard !isClosed, buffer.frameLength > 0 else { return }
        guard let file = openIfNeeded(format: buffer.format) else { return }
        if writeBuffer(buffer, startSeconds: startSeconds, to: file) {
            writeFailureCount = 0
            return
        }
        // AVAudioFile defers ExtAudioFile/AudioConverter setup (CheckClientFormatSet)
        // until the first write(from:). If the very first write fails (e.g. 'fmt?'
        // 1718449215 on an exotic rate/channel pair), reopen once with a canonical
        // 48 kHz Float32 AAC file and retry so the channel is never silently lost.
        if framesWritten == 0, !triedFallbackReopen {
            triedFallbackReopen = true
            self.file = nil
            silenceBuffer = nil
            try? FileManager.default.removeItem(at: url)
            if let fallback = Self.openAudioFile(
                url: url, sampleRate: 48_000, channels: 1, bitRate: nil)
            {
                Self.log.info(
                    "\(self.url.lastPathComponent, privacy: .public) reopened with 48000Hz/1ch AAC fallback")
                self.file = fallback
                if writeBuffer(buffer, startSeconds: startSeconds, to: fallback) {
                    writeFailureCount = 0
                }
            }
        }
    }

    private func writeBuffer(
        _ buffer: AVAudioPCMBuffer, startSeconds: Double?, to file: AVAudioFile
    ) -> Bool {
        let fileFormat = file.processingFormat
        if let start = startSeconds, start.isFinite, start > 0 {
            let clampedStart = min(start, Self.maxGapSeconds)
            let expectedFrame = AVAudioFramePosition((clampedStart * fileFormat.sampleRate).rounded())
            let gap = expectedFrame - framesWritten
            let minGap = AVAudioFramePosition(fileFormat.sampleRate * 0.25)
            let maxGap = AVAudioFramePosition(fileFormat.sampleRate * Self.maxGapSeconds)
            if gap > minGap && gap <= maxGap {
                let padded = appendSilence(to: file, frames: gap)
                framesWritten += padded
                if padded == 0 && framesWritten == 0 {
                    return false
                }
            }
        }
        let toWrite: AVAudioPCMBuffer
        do {
            toWrite = try converter.convert(buffer, to: fileFormat)
        } catch {
            logThrottled(
                "\(self.url.lastPathComponent) buffer dropped: conversion \(buffer.format.sampleRate)Hz/\(buffer.format.channelCount)ch -> \(fileFormat.sampleRate)Hz/\(fileFormat.channelCount)ch failed: \(String(describing: error))"
            )
            return false
        }
        guard toWrite.frameLength > 0 else { return true }
        do {
            try file.write(from: toWrite)
        } catch {
            logThrottled("\(self.url.lastPathComponent) write failed: \(String(describing: error))")
            return false
        }
        framesWritten += AVAudioFramePosition(toWrite.frameLength)
        audioFrames.withLock { $0 += AVAudioFramePosition(toWrite.frameLength) }
        return true
    }

    /// Starts a new file on the next buffer, led by `padSeconds` of silence.
    func reset(padSeconds: Double) {
        guard !isClosed else { return }
        file = nil
        silenceBuffer = nil
        framesWritten = 0
        failedOpenFormat = nil
        triedFallbackReopen = false
        writeFailureCount = 0
        self.padSeconds = padSeconds.isFinite ? max(0, min(padSeconds, Self.maxGapSeconds)) : 0
    }

    func close() {
        isClosed = true
        file = nil
        silenceBuffer = nil
    }

    private func logThrottled(_ message: String) {
        writeFailureCount += 1
        if writeFailureCount <= 3 || writeFailureCount % 100 == 0 {
            Self.log.error("\(message, privacy: .public) (count=\(self.writeFailureCount, privacy: .public))")
        }
    }

    private func openIfNeeded(format: AVAudioFormat) -> AVAudioFile? {
        guard !isClosed else { return nil }
        if let file { return file }
        if let failedOpenFormat, failedOpenFormat == format { return nil }
        let normalized = Self.normalizedAACFormat(for: format, maxChannels: maxChannels)
        var opened = Self.openAudioFile(
            url: url,
            sampleRate: normalized.sampleRate,
            channels: normalized.channels,
            bitRate: bitRate)
        if opened == nil, normalized.sampleRate != 48_000 || normalized.channels != 1 {
            opened = Self.openAudioFile(url: url, sampleRate: 48_000, channels: 1, bitRate: nil)
        }
        guard let opened else {
            failedOpenFormat = format
            return nil
        }
        file = opened
        failedOpenFormat = nil
        if padSeconds > 0 {
            let frames = (padSeconds * opened.processingFormat.sampleRate).rounded()
            framesWritten += appendSilence(to: opened, frames: AVAudioFramePosition(frames))
        }
        padSeconds = 0
        return opened
    }

    private func zeroedSilenceBuffer(for format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if let existing = silenceBuffer, existing.format == format {
            return existing
        }
        guard
            let created = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: Self.maxSilenceChunkFrames)
        else { return nil }
        let list = UnsafeMutableAudioBufferListPointer(created.mutableAudioBufferList)
        for audioBuffer in list {
            if let data = audioBuffer.mData {
                memset(data, 0, Int(audioBuffer.mDataByteSize))
            }
        }
        silenceBuffer = created
        return created
    }

    // Only frames that were actually written are counted, so a failed write
    // leaves the gap owed and the next buffer pads it again.
    private func appendSilence(
        to file: AVAudioFile, frames: AVAudioFramePosition
    ) -> AVAudioFramePosition {
        guard let silence = zeroedSilenceBuffer(for: file.processingFormat) else { return 0 }
        var remaining = frames
        var appended: AVAudioFramePosition = 0
        while remaining > 0 {
            let chunkFrames = AVAudioFrameCount(min(remaining, AVAudioFramePosition(Self.maxSilenceChunkFrames)))
            silence.frameLength = chunkFrames
            do {
                try file.write(from: silence)
            } catch {
                logThrottled(
                    "\(self.url.lastPathComponent) silence write failed: \(String(describing: error))"
                )
                break
            }
            remaining -= AVAudioFramePosition(chunkFrames)
            appended += AVAudioFramePosition(chunkFrames)
        }
        return appended
    }

    // The AAC encoder rejects a bit rate outside the range its sample rate
    // allows: 96 kbps is refused at the 24 kHz / 16 kHz a Bluetooth headset
    // mic delivers, which left the file unopened and the whole channel
    // unrecorded. Fall back to the encoder's own default for that format, and
    // always open with canonical non-interleaved Float32 so CheckClientFormatSet
    // matches BufferConverter output.
    private static func openAudioFile(
        url: URL, sampleRate: Double, channels: AVAudioChannelCount, bitRate: Int?
    ) -> AVAudioFile? {
        let candidates: [Int?] = bitRate != nil ? [bitRate, nil] : [nil]
        for requestedBitRate in candidates {
            do {
                return try AVAudioFile(
                    forWriting: url,
                    settings: aacSettings(
                        sampleRate: sampleRate, channels: channels, bitRate: requestedBitRate),
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false)
            } catch {
                try? FileManager.default.removeItem(at: url)
                log.error(
                    "open \(url.lastPathComponent, privacy: .public) failed at \(sampleRate, privacy: .public)Hz/\(channels, privacy: .public)ch bitRate=\(requestedBitRate ?? 0, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        return nil
    }

    private static func aacSettings(
        sampleRate: Double, channels: AVAudioChannelCount, bitRate: Int?
    ) -> [String: Any] {
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels),
        ]
        if let bitRate {
            settings[AVEncoderBitRateKey] = bitRate
        }
        return settings
    }
}
