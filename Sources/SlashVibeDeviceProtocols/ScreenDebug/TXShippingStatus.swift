import Foundation

public enum TXShippingCommand: String, Codable, Sendable, Equatable {
    case query, arm, cancel, status

    public var operation: UInt8? {
        switch self { case .query: 0; case .arm: 1; case .cancel: 2; case .status: nil }
    }
}

public struct TXShippingStatus: Codable, Sendable, Equatable {
    public let pending: Bool
    public let confirmed: Bool
    public let operation: UInt8
    public let outcome: UInt8
    public let state: UInt8
    public let result: UInt8
    public let guarded: Bool
    public let generation: UInt32

    public init(pending: Bool, confirmed: Bool, operation: UInt8, outcome: UInt8,
                state: UInt8, result: UInt8, guarded: Bool, generation: UInt32) {
        self.pending = pending
        self.confirmed = confirmed
        self.operation = operation
        self.outcome = outcome
        self.state = state
        self.result = result
        self.guarded = guarded
        self.generation = generation
    }

    public var allowsMaintenance: Bool {
        !pending && confirmed && outcome == 3 && state == 0 && result == 0 && !guarded
    }
}

public enum TXShippingError: Error, Sendable, Equatable, LocalizedError {
    case unsupported
    case invalidResponse
    case busy
    case rejected(String)
    case timeout
    case maintenanceBlocked(TXShippingStatus)

    public var errorDescription: String? {
        switch self {
        case .unsupported: "P4 does not support TX shipping commands."
        case .invalidResponse: "Invalid TX shipping response."
        case .busy: "A TX shipping request is already pending. Query its status before continuing."
        case .rejected(let reason): "TX shipping request rejected: \(reason)"
        case .timeout: "TX shipping result is unknown. Query shipping status before retrying ARM."
        case .maintenanceBlocked: "TX shipping mode blocks firmware updates and pairing. Query or cancel shipping mode to confirm NORMAL before continuing."
        }
    }
}
