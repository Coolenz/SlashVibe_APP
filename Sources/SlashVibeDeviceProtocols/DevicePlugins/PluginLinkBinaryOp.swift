import Foundation

/// Closed set of binary ops in the first byte of a WS binary frame (plugin-link-v1 "Message catalog").
/// `0x00` and undefined values disconnect as invalidMessage; the pixel frame (plugin → host) payload is a whole
/// JPEG (SOI..EOI), the audio frame (host → plugin) payload is linear16 PCM, and the speaker PCM
/// (plugin → host) payload is linear16 PCM (32 kHz, mono) in chunks of arbitrary length; none carries an extra header.
public enum PluginLinkBinaryOp {
    public static let displayFrame: UInt8 = 0x01
    public static let micAudioFrame: UInt8 = 0x02
    public static let speakerPCM: UInt8 = 0x03
}
