import Foundation

public struct ScreenLEDObservation: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let bindingGeneration: EndpointBindingGeneration

    public init(enabled: Bool, bindingGeneration: EndpointBindingGeneration) {
        self.enabled = enabled
        self.bindingGeneration = bindingGeneration
    }
}

public protocol ScreenLEDPort: Sendable {
    /// nil queries the current state; non-nil sets it and waits for device confirmation, without persisting preferences.
    func requestLED(enabled: Bool?) async throws -> ScreenLEDObservation
}

public enum ScreenLEDError: Error, Sendable, Equatable {
    case disconnected, busy, unsupported, timeout, invalidResponse, cancelled
    case deviceFailure(String)
    case transportFailure(String)
}

public struct ScreenLEDSnapshot: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case unknown, working, available, disconnected, busy, unsupported, failed
    }

    public let state: State
    public let enabled: Bool?
    public let failure: ScreenLEDError?

    public init(state: State, enabled: Bool? = nil, failure: ScreenLEDError? = nil) {
        self.state = state
        self.enabled = enabled
        self.failure = failure
    }
}
