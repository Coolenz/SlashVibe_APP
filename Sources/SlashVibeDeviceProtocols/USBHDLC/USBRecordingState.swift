import Foundation

/// Address 1 `0x2A` recording state: the host tells the Screen when dictation capture starts and stops, and the Screen plays prompt sounds accordingly; sent once only, with no ACK.
/// Rounds are assigned by the host: a start must be greater than the previous round, a stop must equal the round in progress, and duplicates and out-of-order frames are dropped by the Screen.
/// Firmware: `components/sv_hostlink/src/session/recording_state.h`.
public struct USBRecordingState: Sendable, Equatable, Codable {
    public enum Phase: UInt8, Sendable, Equatable, Codable {
        case started = 1
        case stopped = 2
    }

    public let phase: Phase
    public let round: UInt32

    public init(phase: Phase, round: UInt32) {
        precondition(round != 0, "The round of a recording state is non-zero")
        self.phase = phase
        self.round = round
    }

    /// The body after the type byte; the type byte is prepended by the transport when it writes out.
    public func encoded() -> Data {
        Data([1, phase.rawValue]) + USBBinaryCodec.uint32(round)
    }
}
