import Foundation
import SlashVibeDomain

/// Synthesizes a marker-level baseline JPEG: SOI → SOF0 (8-bit, three components) → SOS → entropy stream (including
/// FF00 stuffing pairs) → EOI. The structure matches the validation surface of DevicePluginDisplayFrameValidator
/// (no DQT/DHT -- the validator only scans markers and does not decode entropy data).
enum DevicePluginDisplayFrameFixture {
    static func baselineJPEG(width: Int = 480, height: Int = 800, entropyBytes: Int = 32) -> Data {
        var bytes: [UInt8] = [0xFF, 0xD8]
        // SOF0: len=17 (2 len + precision 1 + h 2 + w 2 + n 1 + 3 components × 3 bytes).
        bytes += [0xFF, 0xC0, 0x00, 0x11, 0x08,
                  UInt8(height >> 8), UInt8(height & 0xFF),
                  UInt8(width >> 8), UInt8(width & 0xFF), 0x03,
                  0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01]
        // SOS: len=12 (2 len + ns 1 + 3 components × 2 + spectral params 3).
        bytes += [0xFF, 0xDA, 0x00, 0x0C, 0x03,
                  0x01, 0x00, 0x02, 0x11, 0x03, 0x11,
                  0x00, 0x3F, 0x00]
        bytes += [UInt8](repeating: 0x5A, count: entropyBytes)
        bytes += [0xFF, 0x00, 0x33]
        bytes += [0xFF, 0xD9]
        return Data(bytes)
    }
}
