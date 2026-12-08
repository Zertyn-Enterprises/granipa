import AVFoundation
import Accelerate

// The converter input block is @Sendable but runs synchronously inside convert().
private final class PendingInput: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

final class BufferConverter {
    enum ConversionError: Error {
        case failedToCreateConverter
        case failedToCreateConversionBuffer
        case conversionFailed(NSError?)
    }

    private var converter: AVAudioConverter?
    private var downmixScratch: AVAudioPCMBuffer?

    static func matchesStream(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if buffer.format == format || Self.matchesStream(buffer.format, format) {
            return buffer
        }

        // CoreAudio's AVAudioConverter fails with 'fmt?' when downmixing >2
        // channels without a matching AVAudioChannelLayout (e.g. MacBook 3-mic
        // studio arrays or multi-channel USB interfaces). Mix down in Float32
        // with vDSP first, then resample/convert cleanly.
        let source: AVAudioPCMBuffer
        if buffer.format.channelCount > 2,
            format.channelCount <= 2,
            buffer.format.commonFormat == .pcmFormatFloat32,
            let mixed = downmixFloat32(buffer, targetChannels: format.channelCount)
        {
            if Self.matchesStream(mixed.format, format) {
                return mixed.deepCopy() ?? mixed
            }
            source = mixed
        } else {
            source = buffer
        }

        let inputFormat = source.format
        // Recreate when EITHER format changes. Input changes mid-stream when the
        // capture device switches (AirPods in/out, a wired headset, a USB mic);
        // missing that left a converter bound to the old input, failing every
        // buffer and silently killing the channel's transcription after a switch.
        let needsNewConverter =
            converter == nil
            || converter?.inputFormat != inputFormat
            || converter?.outputFormat != format
        if needsNewConverter {
            converter = AVAudioConverter(from: inputFormat, to: format)
            // .none avoids timestamp drift from converter priming.
            converter?.primeMethod = .none
        }
        guard let converter else { throw ConversionError.failedToCreateConverter }

        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(source.frameLength) * ratio).rounded(.up)) + 16
        guard
            let output = AVAudioPCMBuffer(
                pcmFormat: converter.outputFormat, frameCapacity: max(capacity, 1))
        else {
            throw ConversionError.failedToCreateConversionBuffer
        }

        var conversionError: NSError?
        let input = PendingInput(source)
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            guard let next = input.take() else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputStatus.pointee = .haveData
            return next
        }
        guard status != .error else {
            throw ConversionError.conversionFailed(conversionError)
        }
        return output
    }

    private func downmixFloat32(
        _ buffer: AVAudioPCMBuffer, targetChannels: AVAudioChannelCount
    ) -> AVAudioPCMBuffer? {
        let frames = buffer.frameLength
        guard frames > 0, let srcChannels = buffer.floatChannelData else { return nil }
        let inCount = Int(buffer.format.channelCount)
        let outCount = Int(targetChannels)
        guard inCount > 2, outCount == 1 || outCount == 2 else { return nil }

        guard
            let targetFormat = AVAudioFormat(
                standardFormatWithSampleRate: buffer.format.sampleRate,
                channels: targetChannels)
        else { return nil }

        let scratch: AVAudioPCMBuffer
        if let existing = downmixScratch,
            existing.format == targetFormat,
            existing.frameCapacity >= frames
        {
            scratch = existing
        } else if let created = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frames) {
            downmixScratch = created
            scratch = created
        } else {
            return nil
        }
        scratch.frameLength = frames
        guard let dstChannels = scratch.floatChannelData else { return nil }

        let count = vDSP_Length(frames)
        if buffer.format.isInterleaved {
            let base = srcChannels[0]
            let srcStride = vDSP_Stride(inCount)
            if outCount == 1 {
                let dst = dstChannels[0]
                vDSP_vclr(dst, 1, count)
                for ch in 0..<inCount {
                    vDSP_vadd(dst, 1, base + ch, srcStride, dst, 1, count)
                }
                var scale = 1.0 / Float(inCount)
                vDSP_vsmul(dst, 1, &scale, dst, 1, count)
            } else {
                let left = dstChannels[0]
                let right = dstChannels[1]
                vDSP_vclr(left, 1, count)
                vDSP_vclr(right, 1, count)
                var leftCount = 0
                var rightCount = 0
                for ch in 0..<inCount {
                    if ch % 2 == 0 {
                        vDSP_vadd(left, 1, base + ch, srcStride, left, 1, count)
                        leftCount += 1
                    } else {
                        vDSP_vadd(right, 1, base + ch, srcStride, right, 1, count)
                        rightCount += 1
                    }
                }
                var lScale = 1.0 / Float(max(1, leftCount))
                var rScale = 1.0 / Float(max(1, rightCount))
                vDSP_vsmul(left, 1, &lScale, left, 1, count)
                vDSP_vsmul(right, 1, &rScale, right, 1, count)
            }
        } else if outCount == 1 {
            let dst = dstChannels[0]
            vDSP_vclr(dst, 1, count)
            for ch in 0..<inCount {
                vDSP_vadd(dst, 1, srcChannels[ch], 1, dst, 1, count)
            }
            var scale = 1.0 / Float(inCount)
            vDSP_vsmul(dst, 1, &scale, dst, 1, count)
        } else {
            let left = dstChannels[0]
            let right = dstChannels[1]
            vDSP_vclr(left, 1, count)
            vDSP_vclr(right, 1, count)
            var leftCount = 0
            var rightCount = 0
            for ch in 0..<inCount {
                if ch % 2 == 0 {
                    vDSP_vadd(left, 1, srcChannels[ch], 1, left, 1, count)
                    leftCount += 1
                } else {
                    vDSP_vadd(right, 1, srcChannels[ch], 1, right, 1, count)
                    rightCount += 1
                }
            }
            var lScale = 1.0 / Float(max(1, leftCount))
            var rScale = 1.0 / Float(max(1, rightCount))
            vDSP_vsmul(left, 1, &lScale, left, 1, count)
            vDSP_vsmul(right, 1, &rScale, right, 1, count)
        }
        return scratch
    }
}
