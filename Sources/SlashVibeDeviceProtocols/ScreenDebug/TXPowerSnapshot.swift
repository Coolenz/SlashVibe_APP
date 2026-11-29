import Foundation

public struct TXPowerSnapshot: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case unknown, available, invalid, stale, disconnected, paused, unavailable, queryFailed
    }

    public let state: State
    /// Only `available` carries a sample, and the sample's measurement is valid and carries a percentage.
    public let power: USBTXBattery?

    public init(state: State, power: USBTXBattery? = nil) {
        precondition((state == .available) == (power != nil))
        if let power { precondition(power.percent != nil) }
        self.state = state
        self.power = power
    }
}
