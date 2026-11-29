import Foundation

public struct DeviceInitializationCapabilities: Sendable, Equatable {
    public let txRevision: UInt32
    public let supportsCombinedInitialization: Bool
    public let supportsCustomHallRange: Bool

    public init(txRevision: UInt32, supportsCombinedInitialization: Bool, supportsCustomHallRange: Bool = false) {
        self.txRevision = txRevision
        self.supportsCombinedInitialization = supportsCombinedInitialization
        self.supportsCustomHallRange = supportsCustomHallRange
    }
}

public struct DevicePairingStatus: Sendable, Equatable {
    public enum State: String, Sendable { case disabled = "DISABLED", idle = "IDLE", waitingForUSB = "WAIT_USB", running = "RUNNING", complete = "COMPLETE", error = "ERROR" }
    public enum Failure: String, Sendable { case none = "NONE", start = "START", timeout = "TIMEOUT", transport = "TRANSPORT", queueOverflow = "QUEUE_OVERFLOW", screenOTA = "SCREEN_OTA", peer = "PEER" }

    public let state: State
    public let active: Bool
    public let rxConfirmed: Bool
    public let txConfirmed: Bool
    public let failure: Failure
    public let bridgeError: UInt8
    public let queueDrops: UInt32
    public let elapsedMilliseconds: UInt32
    public let result: String
    /// Request echo only; not a readback of the TX effective thresholds.
    public let requestedHallRangeMillivolts: Int?

    public init(state: State, active: Bool, rxConfirmed: Bool, txConfirmed: Bool,
                failure: Failure, bridgeError: UInt8, queueDrops: UInt32,
                elapsedMilliseconds: UInt32, result: String, requestedHallRangeMillivolts: Int? = nil) {
        self.state = state; self.active = active
        self.rxConfirmed = rxConfirmed; self.txConfirmed = txConfirmed
        self.failure = failure; self.bridgeError = bridgeError; self.queueDrops = queueDrops
        self.elapsedMilliseconds = elapsedMilliseconds; self.result = result
        self.requestedHallRangeMillivolts = requestedHallRangeMillivolts
    }
}

/// Every method fails with DeviceInitializationError (or CancellationError).
public protocol DeviceInitializationSession: Sendable {
    func inspect() async throws -> DeviceInitializationCapabilities
    func preflight() async throws
    func start(hallRange: DeviceHallRange, timeout: Duration) async throws
    func poll(timeout: Duration) async throws -> DevicePairingStatus
    func release() async
}

public extension DeviceInitializationSession {
    func start(timeout: Duration) async throws { try await start(hallRange: .default, timeout: timeout) }
}

public protocol DeviceInitializationSessionStarter: Sendable {
    func acquire() async throws -> any DeviceInitializationSession
}

public enum DeviceInitializationError: Error, Sendable, Equatable {
    case busy
    case notConnected
    case unresolvedActivation
    case unsupportedDevice
    case unsupportedFirmware(UInt32)
    case invalidHallRange
    case unsupportedHallRange
    case invalidResponse
    case rejected(String)
    case deviceFailed(String)
    case timeout
    case disconnected
    case cancelled
    case transport(String)
}

public struct DeviceInitializationSnapshot: Sendable, Equatable {
    public enum Phase: Sendable { case idle, checking, preparing, running, succeeded, failed, timedOut, outcomeUnknown }
    public var operationID: UUID?
    public var phase: Phase = .idle
    public var capabilities: DeviceInitializationCapabilities?
    public var requestedHallRange: DeviceHallRange?
    public var observation: DevicePairingStatus?
    public var failure: DeviceInitializationError?
    public var isWorking: Bool { phase == .checking || phase == .preparing || phase == .running }

    public init() {}
}
