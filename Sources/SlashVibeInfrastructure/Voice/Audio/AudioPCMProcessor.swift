@preconcurrency import AVFoundation
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

enum AudioPCMProcessor {
    static func copyPCMBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copiedBuffer = AVAudioPCMBuffer(
            pcmFormat: buffer.format,
            frameCapacity: buffer.frameLength
        ) else {
            return nil
        }

        copiedBuffer.frameLength = buffer.frameLength

        let frames = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let source = buffer.floatChannelData,
                  let destination = copiedBuffer.floatChannelData else {
                return nil
            }
            let sampleCount = buffer.format.isInterleaved ? frames * channelCount : frames
            let byteCount = sampleCount * MemoryLayout<Float>.size
            if buffer.format.isInterleaved {
                memcpy(destination[0], source[0], byteCount)
            } else {
                for channel in 0..<channelCount {
                    memcpy(destination[channel], source[channel], byteCount)
                }
            }

        case .pcmFormatInt16:
            guard let source = buffer.int16ChannelData,
                  let destination = copiedBuffer.int16ChannelData else {
                return nil
            }
            let sampleCount = buffer.format.isInterleaved ? frames * channelCount : frames
            let byteCount = sampleCount * MemoryLayout<Int16>.size
            if buffer.format.isInterleaved {
                memcpy(destination[0], source[0], byteCount)
            } else {
                for channel in 0..<channelCount {
                    memcpy(destination[channel], source[channel], byteCount)
                }
            }

        case .pcmFormatInt32:
            guard let source = buffer.int32ChannelData,
                  let destination = copiedBuffer.int32ChannelData else {
                return nil
            }
            let sampleCount = buffer.format.isInterleaved ? frames * channelCount : frames
            let byteCount = sampleCount * MemoryLayout<Int32>.size
            if buffer.format.isInterleaved {
                memcpy(destination[0], source[0], byteCount)
            } else {
                for channel in 0..<channelCount {
                    memcpy(destination[channel], source[channel], byteCount)
                }
            }

        case .pcmFormatFloat64:
            guard let source = buffer.floatChannelData,
                  let destination = copiedBuffer.floatChannelData else {
                return nil
            }
            let sampleCount = buffer.format.isInterleaved ? frames * channelCount : frames
            let byteCount = sampleCount * MemoryLayout<Float>.size
            if buffer.format.isInterleaved {
                memcpy(destination[0], source[0], byteCount)
            } else {
                for channel in 0..<channelCount {
                    memcpy(destination[channel], source[channel], byteCount)
                }
            }

        default:
            return nil
        }

        return copiedBuffer
    }

    static func downmixToMonoFloat32(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else {
            return nil
        }

        if channelCount == 1 {
            return copyPCMBuffer(buffer)
        }

        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: buffer.format.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let monoBuffer = AVAudioPCMBuffer(
            pcmFormat: monoFormat,
            frameCapacity: buffer.frameLength
        ) else {
            return nil
        }

        monoBuffer.frameLength = buffer.frameLength
        guard let monoData = monoBuffer.floatChannelData?[0] else {
            return nil
        }

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let channelData = buffer.floatChannelData else {
                return nil
            }

            if buffer.format.isInterleaved {
                for frame in 0..<frameCount {
                    var sum: Float = 0
                    for channel in 0..<channelCount {
                        sum += channelData[0][frame * channelCount + channel]
                    }
                    monoData[frame] = sum / Float(channelCount)
                }
            } else {
                for frame in 0..<frameCount {
                    var sum: Float = 0
                    for channel in 0..<channelCount {
                        sum += channelData[channel][frame]
                    }
                    monoData[frame] = sum / Float(channelCount)
                }
            }

        case .pcmFormatInt16:
            guard let channelData = buffer.int16ChannelData else {
                return nil
            }

            if buffer.format.isInterleaved {
                for frame in 0..<frameCount {
                    var sum: Float = 0
                    for channel in 0..<channelCount {
                        let sample = channelData[0][frame * channelCount + channel]
                        sum += Float(sample) / Float(Int16.max)
                    }
                    monoData[frame] = sum / Float(channelCount)
                }
            } else {
                for frame in 0..<frameCount {
                    var sum: Float = 0
                    for channel in 0..<channelCount {
                        let sample = channelData[channel][frame]
                        sum += Float(sample) / Float(Int16.max)
                    }
                    monoData[frame] = sum / Float(channelCount)
                }
            }

        default:
            return nil
        }

        return monoBuffer
    }

    static func makeAudioLevelSample(
        samples: UnsafeMutablePointer<Int16>,
        count: Int
    ) -> AudioLevelSample {
        guard count > 0 else {
            return AudioLevelSample(level: 0, peak: 0)
        }

        let buffer = UnsafeBufferPointer(start: samples, count: count)
        var squareSum = 0.0
        var peak = 0.0

        for sample in buffer {
            let normalized = abs(Double(sample)) / Double(Int16.max)
            squareSum += normalized * normalized
            peak = max(peak, normalized)
        }

        let rms = sqrt(squareSum / Double(count))
        let uiLevel = min(1.0, max(0.0, rms * 10.0))
        return AudioLevelSample(level: uiLevel, peak: min(1.0, peak))
    }
}

private final class ConverterInputState: @unchecked Sendable {
    var didProvideInput = false
}

enum AudioPCMConverter {
    static func convertToTargetFormat(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let frameCapacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 8)
        guard let convertedBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: max(frameCapacity, 256)
        ) else {
            return nil
        }

        let inputState = ConverterInputState()
        var conversionError: NSError?

        let status = converter.convert(to: convertedBuffer, error: &conversionError) { _, outStatus in
            if inputState.didProvideInput {
                outStatus.pointee = .noDataNow
                return nil
            }

            inputState.didProvideInput
                = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, convertedBuffer.frameLength > 0 else {
            return nil
        }

        return convertedBuffer
    }
}
