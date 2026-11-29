import Foundation
import SlashVibeDeviceProtocols

/// Codex IPC frame codec — wire format of the ChatGPT.app IPCRouter (write-capable client side).
///
/// Frame = 4-byte little-endian UInt32 payload length + UTF-8 JSON (confirmed from the implementation embedded
/// in app.asar and verified on a real device; not NDJSON, not WebSocket). The protocol limit is 256MB;
/// here a practical 32MB limit is used (snapshots measured ~76KB), and exceeding it is treated as a corrupted stream.
public enum CodexIPCFrameCodec {

    public static let maxFrameLength = 33_554_432

    public enum FrameError: Error, Equatable {
        /// Length prefix is 0 or exceeds `maxFrameLength` — the stream is corrupted and the caller should disconnect.
        case invalidLength(UInt32)
    }

    /// Encode one outbound frame; returns nil when the object cannot be serialized (the caller treats it as a contract violation).
    public static func encode(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              let payload = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return nil }
        var length = UInt32(payload.count).littleEndian
        return Data(bytes: &length, count: 4) + payload
    }

    /// Pop one complete frame from the head of the buffer; returns nil if the frame is incomplete, throws `FrameError` if the length is illegal.
    public static func popFrame(from buffer: inout Data) throws(FrameError) -> Data? {
        guard buffer.count >= 4 else { return nil }
        let header = [UInt8](buffer.prefix(4))
        let raw = UInt32(header[0])
            | UInt32(header[1]) << 8
            | UInt32(header[2]) << 16
            | UInt32(header[3]) << 24
        guard raw > 0, raw <= maxFrameLength else {
            throw .invalidLength(raw)
        }
        let length = Int(raw)
        guard buffer.count - 4 >= length else { return nil }
        let payload = buffer.subdata(in: 4..<(4 + length))
        buffer.removeSubrange(0..<(4 + length))
        return payload
    }
}
