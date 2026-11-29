import Foundation
import SlashVibeDomain

public enum WirelessHallOperation: Sendable, Equatable {
    case query, start, cancel, sample
    case startRange(UInt16), setRange(UInt16), stream(Bool), led(Bool)
    public var isStart: Bool { if case .startRange = self { return true }; return self == .start }
}

public struct WirelessHallObservation: Sendable, Equatable, Codable {
    public enum State: UInt8, Sendable, Codable { case disabled, idle, capturing, saving, ready, failed }
    public enum Result: UInt8, Sendable, Codable { case ok, notEnabled, invalid, busy, noSample, timeout, cancelled, storage }
    public enum Position: UInt8, Sendable, Codable { case unknown, open, closed }
    public let state: State
    public let result: Result
    public let calibrated: Bool
    public let sampleValid: Bool
    public let position: Position
    public let remote: WirelessHallRemoteReading?
    public var isActive: Bool { state == .capturing || state == .saving }

    public init(state: State, result: Result, calibrated: Bool, sampleValid: Bool, position: Position, remote: WirelessHallRemoteReading? = nil) {
        self.state = state; self.result = result; self.calibrated = calibrated
        self.sampleValid = sampleValid; self.position = position; self.remote = remote
    }
}

/// Each request is serialized and bounded, and returns a complete correlated reply.
/// Errors are WirelessHallCalibrationError or CancellationError.
public protocol WirelessHallCalibrationSession: Sendable {
    func request(_ operation: WirelessHallOperation, timeout: Duration) async throws -> WirelessHallObservation
    func release() async
}

public protocol WirelessHallCalibrationSessionStarter: Sendable {
    func acquire() async throws -> any WirelessHallCalibrationSession
}

public enum WirelessHallCalibrationError: Error, Sendable, Equatable, Codable {
    case busy, unresolvedActivation, unsupported, invalidResponse, timeout, disconnected
    case deviceRejected(WirelessHallObservation.Result)
    case transport(String)
}

public struct WirelessHallCalibrationSnapshot: Sendable, Equatable, Codable {
    public enum Phase: String, Sendable, Codable { case idle, checking, preparing, running, cancelling, succeeded, settingsSaved, cancelled, failed, outcomeUnknown }
    public var phase: Phase = .idle
    public var observation: WirelessHallObservation?
    public var capture: WirelessHallCapture?
    public var failure: WirelessHallCalibrationError?
    public var isWorking: Bool { [.checking, .preparing, .running, .cancelling].contains(phase) }
    public init() {}
}

/// Integer mV only; 0xffff means invalid, never zero volts.
public struct WirelessHallRemoteReading: Sendable, Equatable, Codable {
    /// flags bit layout: 0-2 mirror state, 3 baseline valid, 4 mirror sampleValid, 5-6 mirror position,
    /// 8 LED, 9 STREAM, 10 measurement valid; bit 7 and 11-15 are reserved, and their appearance in a response makes the whole response invalid.
    public enum Flags {
        public static let stateMask: UInt16 = 0x7
        public static let baselineValidMask: UInt16 = 0x8
        public static let sampleValidMask: UInt16 = 0x10
        public static let positionMask: UInt16 = 0x3 << 5
        public static let ledMask: UInt16 = 0x100
        public static let streamMask: UInt16 = 0x200
        public static let measurementValidMask: UInt16 = 0x400
        public static let definedMask: UInt16 =
            stateMask | baselineValidMask | sampleValidMask | positionMask | ledMask | streamMask | measurementValidMask
        public static let reservedMask: UInt16 = ~definedMask
    }
    public let flags: UInt16
    public let normalizedMV: UInt16
    public let baselineMV: UInt16
    public let rangeMV: UInt16
    public let physicalMV: UInt16
    public let rawADC: UInt16
    public let supplyMV: UInt16
    public let sampleSequence: UInt8
    public let deviceTimeMS: UInt32
    public let receivedMS: UInt32
    public let ageMS: UInt32
    public var ledEnabled: Bool { flags & Flags.ledMask != 0 }
    public var streamEnabled: Bool { flags & Flags.streamMask != 0 }
    public var measurementValid: Bool {
        flags & Flags.measurementValidMask != 0
            && normalizedMV != 0xffff && physicalMV != 0xffff && rawADC != 0xffff && supplyMV != 0xffff
    }
    public var deviationMV: Int? { flags & Flags.baselineValidMask != 0 && measurementValid ? abs(Int(normalizedMV) - Int(baselineMV)) : nil }
    public var lowerMV: Int? { flags & Flags.baselineValidMask != 0 ? max(0, Int(baselineMV) - Int(rangeMV)) : nil }
    public var upperMV: Int? { flags & Flags.baselineValidMask != 0 ? min(3300, Int(baselineMV) + Int(rangeMV)) : nil }
    public init(flags: UInt16, normalizedMV: UInt16, baselineMV: UInt16, rangeMV: UInt16,
                physicalMV: UInt16, rawADC: UInt16, supplyMV: UInt16, sampleSequence: UInt8 = 0,
                deviceTimeMS: UInt32 = 0, receivedMS: UInt32 = 0, ageMS: UInt32 = 0) {
        self.flags = flags; self.normalizedMV = normalizedMV; self.baselineMV = baselineMV; self.rangeMV = rangeMV
        self.physicalMV = physicalMV; self.rawADC = rawADC; self.supplyMV = supplyMV
        self.sampleSequence = sampleSequence; self.deviceTimeMS = deviceTimeMS; self.receivedMS = receivedMS; self.ageMS = ageMS
    }
}
public enum WirelessHallCondition: String, Sendable, Codable, CaseIterable {
    case transition, dockedClosed = "docked_closed", dockedOpen = "docked_open"
    case detachedClosed = "detached_closed", detachedOpen = "detached_open"
}
public struct WirelessHallCaptureRecord: Sendable, Equatable, Codable {
    public let hostReceivedAt: Date
    public let condition: WirelessHallCondition
    public let observation: WirelessHallObservation
    public init(hostReceivedAt: Date, condition: WirelessHallCondition, observation: WirelessHallObservation) {
        self.hostReceivedAt = hostReceivedAt; self.condition = condition; self.observation = observation
    }
}
public struct WirelessHallCapture: Sendable, Equatable, Codable {
    /// Duration cap: the whole-second count at which full-load sampling (80ms polling, at most 1 record per round after receivedMS dedup) will not reach maxRecords.
    public enum Limits {
        public static let maxDurationSeconds = 120
        public static let maxRecords = 2048
    }
    public var active = false
    public var condition: WirelessHallCondition = .transition
    public var records: [WirelessHallCaptureRecord] = []
    public var originalStreamEnabled: Bool?
    public var restorationConfirmed = false
    public var streamInterrupted = false
    public var stale = true
    public var startedAt = Date()
    public init() {}
}
