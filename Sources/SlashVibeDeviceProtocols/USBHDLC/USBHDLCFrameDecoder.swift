import Foundation

/// Incremental `pw_hdlc` decoder on the serial byte stream: bytes in, complete frames out.
///
/// Bad frames, over-long frames and malformed frames are dropped here and recovery is automatic at the next frame boundary, without throwing upward;
/// a drop only affects that one frame, and callers observe it through `rejectedFrameCount`.
/// Call `reset()` first when the serial port disconnects or the connection changes; a half frame from the old connection must not enter the new connection.
public struct USBHDLCFrameDecoder: Sendable {
    /// Content of the current frame (after unescaping): address, control byte, body, FCS.
    private var content = Data()
    /// The start flag has been seen, and later bytes belong to the current frame. Bytes before the first flag are noise.
    private var insideFrame = false
    /// The previous byte was an escape; the next byte must be restored first.
    private var escaped = false
    /// The current frame is already known to be invalid; bytes are only consumed until the end flag.
    private var poisoned = false
    /// Number of frames dropped because of checksum failure, over-length or malformed format.
    public private(set) var rejectedFrameCount: UInt = 0

    public init() {}

    public mutating func append(_ bytes: Data) -> [USBHDLCFrame] {
        var frames: [USBHDLCFrame] = []
        for byte in bytes {
            switch byte {
            case USBHDLCFrameCodec.flag:
                // The end flag is also the start flag of the next frame; two adjacent flags have no content between them and produce no frame.
                if escaped { poisoned = true }
                escaped = false
                if insideFrame, !content.isEmpty || poisoned { finish(into: &frames) }
                insideFrame = true
            case USBHDLCFrameCodec.escape:
                guard insideFrame else { continue }
                // An escape can only be followed by an escaped byte; another escape after it means this frame is already corrupted.
                if escaped { poisoned = true }
                escaped = true
            default:
                guard insideFrame else { continue }
                if escaped {
                    escaped = false
                    consume(byte ^ USBHDLCFrameCodec.escapeXor)
                } else {
                    consume(byte)
                }
            }
        }
        return frames
    }

    /// Drops the unfinished half frame and clears the drop counter. Call before a new connection starts reading bytes.
    public mutating func reset() {
        content.removeAll(keepingCapacity: true)
        insideFrame = false
        escaped = false
        poisoned = false
        rejectedFrameCount = 0
    }

    private mutating func consume(_ byte: UInt8) {
        guard !poisoned else { return }
        // Content is judged invalid as soon as it exceeds the limit and the buffer stops growing: a corrupted stream with no end flag cannot inflate memory.
        guard content.count < USBHDLCFrameCodec.contentLengthRange.upperBound else {
            poisoned = true
            content.removeAll(keepingCapacity: true)
            return
        }
        content.append(byte)
    }

    private mutating func finish(into frames: inout [USBHDLCFrame]) {
        defer {
            content.removeAll(keepingCapacity: true)
            poisoned = false
        }
        guard !poisoned, let frame = USBHDLCFrameCodec.decodeContent(content) else {
            rejectedFrameCount += 1
            return
        }
        frames.append(frame)
    }
}
