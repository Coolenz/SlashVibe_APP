import Foundation

public struct AudioInputRoutingSnapshot: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case idle
        case starting
        case active
        case failed
    }

    public var phase: Phase = .idle
    public var route: AudioInputRoute?
    public var sessionID: UInt64 = 0
    public var deviceUID: String?
    public var outputSampleRateHz: Int?
    public var fallbackReason: String?

    public init(
        phase: Phase = .idle,
        route: AudioInputRoute? = nil,
        sessionID: UInt64 = 0,
        deviceUID: String? = nil,
        outputSampleRateHz: Int? = nil,
        fallbackReason: String? = nil
    ) {
        self.phase = phase
        self.route = route
        self.sessionID = sessionID
        self.deviceUID = deviceUID
        self.outputSampleRateHz = outputSampleRateHz
        self.fallbackReason = fallbackReason
    }
}
