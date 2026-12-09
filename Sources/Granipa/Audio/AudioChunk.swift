import AVFoundation
import Accelerate

// Safe to send across isolation domains only because every chunk wraps a
// uniquely-owned buffer that is never mutated after creation.
struct AudioChunk: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let startSeconds: Double?
}

extension AVAudioPCMBuffer {
    func deepCopy() -> AVAudioPCMBuffer? {
        guard frameLength > 0,
            let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength)
        else {
            return nil
        }
        copy.frameLength = frameLength
        let source = UnsafeMutableAudioBufferListPointer(mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (src, dst) in zip(source, destination) {
            guard let srcData = src.mData, let dstData = dst.mData else { return nil }
            memcpy(dstData, srcData, Int(min(src.mDataByteSize, dst.mDataByteSize)))
        }
        return copy
    }

    var rmsLevel: Float {
        guard frameLength > 0 else { return 0 }
        let frames = vDSP_Length(frameLength)
        let channels = max(1, Int(format.channelCount))
        let sampleStride = vDSP_Stride(stride)

        if let channelData = floatChannelData {
            var total: Float = 0
            if format.isInterleaved {
                let base = channelData[0]
                for channel in 0..<channels {
                    var rms: Float = 0
                    vDSP_rmsqv(base + channel, sampleStride, &rms, frames)
                    total += rms
                }
            } else {
                for channel in 0..<channels {
                    var rms: Float = 0
                    vDSP_rmsqv(channelData[channel], 1, &rms, frames)
                    total += rms
                }
            }
            return total / Float(channels)
        }

        if let int16Data = int16ChannelData {
            let scale = 1.0 / Float(Int16.max)
            let count = Int(frameLength)
            var total: Float = 0
            for channel in 0..<channels {
                let ptr = format.isInterleaved ? int16Data[0] + channel : int16Data[channel]
                let step = format.isInterleaved ? channels : 1
                var sumSq: Double = 0
                for frame in 0..<count {
                    let s = Double(Float(ptr[frame * step]) * scale)
                    sumSq += s * s
                }
                total += Float((sumSq / Double(count)).squareRoot())
            }
            return total / Float(channels)
        }

        if let int32Data = int32ChannelData {
            let scale = 1.0 / Float(Int32.max)
            let count = Int(frameLength)
            var total: Float = 0
            for channel in 0..<channels {
                let ptr = format.isInterleaved ? int32Data[0] + channel : int32Data[channel]
                let step = format.isInterleaved ? channels : 1
                var sumSq: Double = 0
                for frame in 0..<count {
                    let s = Double(Float(ptr[frame * step]) * scale)
                    sumSq += s * s
                }
                total += Float((sumSq / Double(count)).squareRoot())
            }
            return total / Float(channels)
        }

        return 0
    }
}
