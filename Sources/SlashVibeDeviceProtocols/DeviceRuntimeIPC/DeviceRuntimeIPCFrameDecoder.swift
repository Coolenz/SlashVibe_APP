import Foundation

public enum DeviceRuntimeIPCFrameDecoderError: Error, Equatable {
    case oversizePayload(Int)
    case unknownChannel(UInt8)
    case unknownKind(UInt8)
    case reservedNotZero(UInt16)
}

/// Incremental frame decoder for streaming sockets whose data arrives in segments: bytes in, complete frames out.
/// Any decoding error is a protocol-level error, and the caller should disconnect and make no recovery attempt.
public struct DeviceRuntimeIPCFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ bytes: Data) throws -> [DeviceRuntimeIPCFrame] {
        buffer.append(bytes)
        var frames: [DeviceRuntimeIPCFrame] = []
        while true {
            guard buffer.count >= DeviceRuntimeIPCFrame.headerLength else { break }
            let length = readLE32(at: buffer.startIndex)
            guard length <= DeviceRuntimeIPCFrame.maximumPayloadLength else {
                throw DeviceRuntimeIPCFrameDecoderError.oversizePayload(length)
            }
            let total = DeviceRuntimeIPCFrame.headerLength + length
            guard buffer.count >= total else { break }

            let headerStart = buffer.startIndex
            let channelRaw = buffer[buffer.index(headerStart, offsetBy: 4)]
            let kindRaw = buffer[buffer.index(headerStart, offsetBy: 5)]
            let reserved = readLE16(at: buffer.index(headerStart, offsetBy: 6))
            guard let channel = DeviceRuntimeIPCChannel(rawValue: channelRaw) else {
                throw DeviceRuntimeIPCFrameDecoderError.unknownChannel(channelRaw)
            }
            guard let kind = DeviceRuntimeIPCKind(rawValue: kindRaw) else {
                throw DeviceRuntimeIPCFrameDecoderError.unknownKind(kindRaw)
            }
            guard reserved == 0 else {
                throw DeviceRuntimeIPCFrameDecoderError.reservedNotZero(reserved)
            }

            let payloadStart = buffer.index(headerStart, offsetBy: DeviceRuntimeIPCFrame.headerLength)
            let payloadEnd = buffer.index(payloadStart, offsetBy: length)
            let payload = buffer.subdata(in: payloadStart..<payloadEnd)
            buffer.removeSubrange(buffer.startIndex..<payloadEnd)
            frames.append(DeviceRuntimeIPCFrame(channel: channel, kind: kind, payload: payload))
        }
        return frames
    }

    private func readLE32(at index: Data.Index) -> Int {
        var value: UInt32 = 0
        for offset in stride(from: 3, through: 0, by: -1) {
            value = (value << 8) | UInt32(buffer[buffer.index(index, offsetBy: offset)])
        }
        return Int(value)
    }

    private func readLE16(at index: Data.Index) -> UInt16 {
        var value: UInt16 = 0
        for offset in stride(from: 1, through: 0, by: -1) {
            value = (value << 8) | UInt16(buffer[buffer.index(index, offsetBy: offset)])
        }
        return value
    }
}
