import Foundation

public enum USBHostDisplayStateError: Error, Equatable, Sendable {
    case invalidLength
    case invalidFields
}

public struct USBHostDisplayStatePayload: Equatable, Sendable {
    public enum State: UInt8, Equatable, Sendable {
        case asleep = 0
        case awake = 1
    }

    public let state: State

    public init(state: State) { self.state = state }

    public func encoded() -> Data { Data([1, state.rawValue, 0, 0]) }

    public static func decode(_ payload: Data) throws -> Self {
        guard payload.count == 4 else { throw USBHostDisplayStateError.invalidLength }
        let bytes = Array(payload)
        guard bytes[0] == 1, bytes[2] == 0, bytes[3] == 0,
              let state = State(rawValue: bytes[1]) else {
            throw USBHostDisplayStateError.invalidFields
        }
        return Self(state: state)
    }
}
