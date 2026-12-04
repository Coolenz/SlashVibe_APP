import Foundation

/// Frame structure admission check (plugin-link-v1 "Host admission validation") -- a marker-level pure function that does not decode
/// entropy data. On the device a bad frame is fatal (it stops admission for that video session generation), so the host
/// blocks it before forwarding; returning nil means the structure is valid, and entropy validity is still verified independently by device-side hardware decoding.
/// Lives in Domain rather than Protocols: the rejection reason is a business invariant of the display surface, not a wire codec shape.
public enum DevicePluginDisplayFrameValidator {
    public static func validate(
        jpeg: Data,
        expectedWidth: Int,
        expectedHeight: Int,
        maxBytes: Int
    ) -> DevicePluginFrameRejectionReason? {
        guard !jpeg.isEmpty else { return .malformed }
        guard jpeg.count <= maxBytes else { return .tooLarge }
        let bytes = [UInt8](jpeg)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return .malformed }
        guard bytes[bytes.count - 2] == 0xFF, bytes[bytes.count - 1] == 0xD9 else { return .malformed }

        var foundBaselineFrame = false
        var sawProgressive = false
        var sawStartOfScan = false
        var inEntropy = false
        var index = 2
        while index < bytes.count {
            if inEntropy {
                // Entropy stream bytes are arbitrary; only FF triggers interpretation. FF followed by 00 (byte stuffing) or RST
                // continues scanning; any other marker falls back to segment mode (EOI/SOS/APPn are all legal).
                if bytes[index] != 0xFF {
                    index += 1
                    continue
                }
                var markerIndex = index + 1
                while markerIndex < bytes.count, bytes[markerIndex] == 0xFF {
                    markerIndex += 1
                }
                guard markerIndex < bytes.count else { return .malformed }
                switch bytes[markerIndex] {
                case 0x00, 0xD0...0xD7:
                    index = markerIndex + 1
                default:
                    inEntropy = false
                }
                continue
            }
            guard bytes[index] == 0xFF else { return .malformed }
            var markerIndex = index + 1
            // Consecutive FFs are legal padding; the marker is the first non-FF byte.
            while markerIndex < bytes.count, bytes[markerIndex] == 0xFF {
                markerIndex += 1
            }
            guard markerIndex < bytes.count else { return .malformed }
            let marker = bytes[markerIndex]
            switch marker {
            case 0xD9:
                // EOI must land exactly in the last two bytes -- multi-image concatenation and trailing data are blocked here.
                guard markerIndex == bytes.count - 1 else { return .malformed }
                index = bytes.count
            case 0x01, 0xD0...0xD7:
                index = markerIndex + 1
            case 0xC0:
                guard let frame = parseStartOfFrame(bytes, at: markerIndex) else { return .malformed }
                guard frame.precision == 8, frame.components == 3 else { return .malformed }
                guard frame.width == expectedWidth, frame.height == expectedHeight else { return .sizeMismatch }
                foundBaselineFrame = true
                index = frame.next
            case 0xC2:
                sawProgressive = true
                guard let frame = parseStartOfFrame(bytes, at: markerIndex) else { return .malformed }
                index = frame.next
            default:
                // All other markers are segments with a length field (u16, including its own two bytes); after the SOS segment header
                // comes the entropy stream.
                if marker == 0xDA {
                    sawStartOfScan = true
                }
                guard let length = segmentLength(bytes, at: markerIndex), length >= 2,
                      markerIndex + 1 + length <= bytes.count else { return .malformed }
                index = markerIndex + 1 + length
                if marker == 0xDA {
                    inEntropy = true
                }
            }
        }
        if sawProgressive { return .progressive }
        guard foundBaselineFrame, sawStartOfScan else { return .malformed }
        return nil
    }

    private struct StartOfFrame {
        let precision: UInt8
        let width: Int
        let height: Int
        let components: UInt8
        let next: Int
    }

    /// SOF segment layout: FF C0 | len u16 | precision | height u16 | width u16 | components.
    /// markerIndex points to the marker byte itself (C0), and len is big-endian starting at markerIndex+1.
    private static func parseStartOfFrame(_ bytes: [UInt8], at markerIndex: Int) -> StartOfFrame? {
        guard let length = segmentLength(bytes, at: markerIndex), length >= 8,
              markerIndex + 1 + length <= bytes.count else { return nil }
        let base = markerIndex + 3
        return StartOfFrame(
            precision: bytes[base],
            width: Int(bytes[base + 3]) << 8 | Int(bytes[base + 4]),
            height: Int(bytes[base + 1]) << 8 | Int(bytes[base + 2]),
            components: bytes[base + 5],
            next: markerIndex + 1 + length)
    }

    private static func segmentLength(_ bytes: [UInt8], at markerIndex: Int) -> Int? {
        guard markerIndex + 3 <= bytes.count else { return nil }
        return Int(bytes[markerIndex + 1]) << 8 | Int(bytes[markerIndex + 2])
    }
}
