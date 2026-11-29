import Foundation

/// Device Runtime IPC v1 outer frame: 8-byte header (u32 payloadLength LE, u8 channel, u8 kind, u16 reserved=0) + payload.
/// Authority on byte layout: docs/modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1.md "Frame format".
public struct DeviceRuntimeIPCFrame: Equatable, Sendable {
    public static let headerLength = 8
    public static let maximumPayloadLength = 1 << 20

    public let channel: DeviceRuntimeIPCChannel
    public let kind: DeviceRuntimeIPCKind
    public let payload: Data

    public init(channel: DeviceRuntimeIPCChannel, kind: DeviceRuntimeIPCKind, payload: Data) {
        precondition(
            payload.count <= Self.maximumPayloadLength,
            "IPC payload \(payload.count) exceeds cap \(Self.maximumPayloadLength)"
        )
        self.channel = channel
        self.kind = kind
        self.payload = payload
    }

    public var encoded: Data {
        var data = Data(capacity: Self.headerLength + payload.count)
        data.appendLE(UInt32(payload.count))
        data.append(channel.rawValue)
        data.append(kind.rawValue)
        data.appendLE(UInt16(0))
        data.append(payload)
        return data
    }
}

extension Data {
    /// Append little-endian fixed-width integers; used only by the IPC frame header.
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
