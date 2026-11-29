import Foundation

public enum ScreenDebugCommand: String, Codable, Sendable, Equatable {
    case input
    case inspect
    case shipping
    case version
    case health
}

public struct ScreenDebugUARTProtocolErrors: Codable, Sendable, Equatable {
    public let cobsErrors: UInt32
    public let oversizeRecords: UInt32
    public let shortRecords: UInt32
    public let versionErrors: UInt32
    public let channelErrors: UInt32
    public let sequenceErrors: UInt32
    public let lengthErrors: UInt32
    public let crcErrors: UInt32

    public init(
        cobsErrors: UInt32,
        oversizeRecords: UInt32,
        shortRecords: UInt32,
        versionErrors: UInt32,
        channelErrors: UInt32,
        sequenceErrors: UInt32,
        lengthErrors: UInt32,
        crcErrors: UInt32
    ) {
        self.cobsErrors = cobsErrors
        self.oversizeRecords = oversizeRecords
        self.shortRecords = shortRecords
        self.versionErrors = versionErrors
        self.channelErrors = channelErrors
        self.sequenceErrors = sequenceErrors
        self.lengthErrors = lengthErrors
        self.crcErrors = crcErrors
    }
}

public struct ScreenDebugMicDiagnostics: Codable, Sendable, Equatable {
    public let started: Bool
    public let runtimeReady: Bool
    public let controlStartResult: Int32
    public let audioStartResult: Int32
    public let uartRecords: UInt32
    public let uartBytes: UInt32
    public let uartReadErrors: UInt32
    public let uartPartialBytes: UInt32
    public let uartFrameErrors: UInt32
    public let controlPayloadErrors: UInt32
    public let statusRecords: UInt32
    public let otaRecords: UInt32?
    public let lastUARTActivityMilliseconds: UInt32
    public let sequenceGaps: UInt32
    public let eventOverflows: UInt32
    public let uartProtocolErrors: ScreenDebugUARTProtocolErrors?

    public init(
        started: Bool,
        runtimeReady: Bool,
        controlStartResult: Int32,
        audioStartResult: Int32,
        uartRecords: UInt32,
        uartBytes: UInt32,
        uartReadErrors: UInt32,
        uartPartialBytes: UInt32,
        uartFrameErrors: UInt32,
        controlPayloadErrors: UInt32,
        statusRecords: UInt32,
        otaRecords: UInt32? = nil,
        lastUARTActivityMilliseconds: UInt32,
        sequenceGaps: UInt32,
        eventOverflows: UInt32,
        uartProtocolErrors: ScreenDebugUARTProtocolErrors? = nil
    ) {
        self.started = started
        self.runtimeReady = runtimeReady
        self.controlStartResult = controlStartResult
        self.audioStartResult = audioStartResult
        self.uartRecords = uartRecords
        self.uartBytes = uartBytes
        self.uartReadErrors = uartReadErrors
        self.uartPartialBytes = uartPartialBytes
        self.uartFrameErrors = uartFrameErrors
        self.controlPayloadErrors = controlPayloadErrors
        self.statusRecords = statusRecords
        self.otaRecords = otaRecords
        self.lastUARTActivityMilliseconds = lastUARTActivityMilliseconds
        self.sequenceGaps = sequenceGaps
        self.eventOverflows = eventOverflows
        self.uartProtocolErrors = uartProtocolErrors
    }
}

public struct ScreenDebugInputDiagnostics: Codable, Sendable, Equatable {
    public let ready: Bool
    public let depth: UInt32
    public let submitted: UInt32
    public let consumed: UInt32
    public let rejectedNotReady: UInt32
    public let rejectedFull: UInt32
    public let discardedStale: UInt32
    public let resets: UInt32
    public let lastSubmitted: UInt32
    public let lastConsumed: UInt32

    public init(
        ready: Bool,
        depth: UInt32,
        submitted: UInt32,
        consumed: UInt32,
        rejectedNotReady: UInt32,
        rejectedFull: UInt32,
        discardedStale: UInt32,
        resets: UInt32,
        lastSubmitted: UInt32,
        lastConsumed: UInt32
    ) {
        self.ready = ready
        self.depth = depth
        self.submitted = submitted
        self.consumed = consumed
        self.rejectedNotReady = rejectedNotReady
        self.rejectedFull = rejectedFull
        self.discardedStale = discardedStale
        self.resets = resets
        self.lastSubmitted = lastSubmitted
        self.lastConsumed = lastConsumed
    }
}

/// Cross-process observation form of input diagnostics: diagnostic value + fence generation (in-process this is the transport callback pair;
/// after crossing threads a tuple is not encodable, so it is wrapped as a single value).
public struct ScreenDebugInputDiagnosticsObservation: Codable, Sendable, Equatable {
    public let diagnostics: ScreenDebugInputDiagnostics
    public let bindingGeneration: EndpointBindingGeneration

    public init(diagnostics: ScreenDebugInputDiagnostics, bindingGeneration: EndpointBindingGeneration) {
        self.diagnostics = diagnostics
        self.bindingGeneration = bindingGeneration
    }
}

public struct ScreenDebugControlRequest: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public let version: Int
    public let id: UUID
    public let command: ScreenDebugCommand
    public let input: ScreenInputEventKind?
    public let shipping: TXShippingCommand?

    public init(
        version: Int = Self.currentVersion,
        id: UUID,
        command: ScreenDebugCommand,
        input: ScreenInputEventKind? = nil,
        shipping: TXShippingCommand? = nil
    ) {
        self.version = version
        self.id = id
        self.command = command
        self.input = input
        self.shipping = shipping
    }
}

public struct ScreenDebugPerfDiagnostics: Codable, Sendable, Equatable {
    public let page: String?
    public let focus: UInt32?
    public let count: UInt32?
    public let phase: String?
    public let animationPaused: Bool?
    public let fps: Double?
    public let low: Double?
    public let averageMilliseconds: Double?
    public let maximumMilliseconds: Double?
    public let refreshTotal: UInt64?
    public let invalidationTotal: UInt64?
    public let windowsCompleted: UInt64?
    public let sampleMicroseconds: UInt64?
    public let lvglRunning: Bool?
    public let lvglRuntimeMicroseconds32: UInt32?
    public let lvglCore: Int32?
    public let overlayEnabled: Bool?

    public init(
        page: String? = nil,
        focus: UInt32? = nil,
        count: UInt32? = nil,
        phase: String? = nil,
        animationPaused: Bool? = nil,
        fps: Double? = nil,
        low: Double? = nil,
        averageMilliseconds: Double? = nil,
        maximumMilliseconds: Double? = nil,
        refreshTotal: UInt64? = nil,
        invalidationTotal: UInt64? = nil,
        windowsCompleted: UInt64? = nil,
        sampleMicroseconds: UInt64? = nil,
        lvglRunning: Bool? = nil,
        lvglRuntimeMicroseconds32: UInt32? = nil,
        lvglCore: Int32? = nil,
        overlayEnabled: Bool? = nil
    ) {
        self.page = page
        self.focus = focus
        self.count = count
        self.phase = phase
        self.animationPaused = animationPaused
        self.fps = fps
        self.low = low
        self.averageMilliseconds = averageMilliseconds
        self.maximumMilliseconds = maximumMilliseconds
        self.refreshTotal = refreshTotal
        self.invalidationTotal = invalidationTotal
        self.windowsCompleted = windowsCompleted
        self.sampleMicroseconds = sampleMicroseconds
        self.lvglRunning = lvglRunning
        self.lvglRuntimeMicroseconds32 = lvglRuntimeMicroseconds32
        self.lvglCore = lvglCore
        self.overlayEnabled = overlayEnabled
    }
}

public struct ScreenDebugInspection: Codable, Sendable, Equatable {
    public let device: ScreenFirmwareDeviceObservation
    public let mic: ScreenDebugMicDiagnostics?
    public let input: ScreenDebugInputDiagnostics?
    public let perf: ScreenDebugPerfDiagnostics?
    public let hostLinkStatus: String?
    public let hostLinkCounters: String?
    public let hostLinkPipeline: String?
    public let uptimeMilliseconds: UInt32?

    public init(
        device: ScreenFirmwareDeviceObservation,
        mic: ScreenDebugMicDiagnostics?,
        input: ScreenDebugInputDiagnostics?,
        perf: ScreenDebugPerfDiagnostics? = nil,
        hostLinkStatus: String? = nil,
        hostLinkCounters: String? = nil,
        hostLinkPipeline: String? = nil,
        uptimeMilliseconds: UInt32? = nil
    ) {
        self.device = device
        self.mic = mic
        self.input = input
        self.perf = perf
        self.hostLinkStatus = hostLinkStatus
        self.hostLinkCounters = hostLinkCounters
        self.hostLinkPipeline = hostLinkPipeline
        self.uptimeMilliseconds = uptimeMilliseconds
    }
}

public struct ScreenDebugControlError: Codable, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct ScreenDebugControlResponse: Codable, Sendable, Equatable {
    public let version: Int
    public let id: UUID?
    public let ok: Bool
    public let inspection: ScreenDebugInspection?
    public let shipping: TXShippingStatus?
    public let firmwareVersion: String?
    public let firmwareHealth: ScreenFirmwareHealthSnapshot?
    public let error: ScreenDebugControlError?

    public init(
        version: Int = ScreenDebugControlRequest.currentVersion,
        id: UUID?,
        ok: Bool,
        inspection: ScreenDebugInspection? = nil,
        shipping: TXShippingStatus? = nil,
        firmwareVersion: String? = nil,
        firmwareHealth: ScreenFirmwareHealthSnapshot? = nil,
        error: ScreenDebugControlError? = nil
    ) {
        self.version = version
        self.id = id
        self.ok = ok
        self.inspection = inspection
        self.firmwareVersion = firmwareVersion
        self.firmwareHealth = firmwareHealth
        self.shipping = shipping
        self.error = error
    }
}

public protocol ScreenDebugInspector: Sendable {
    func inspectScreenDebug() async throws -> ScreenDebugInspection
}

public protocol ScreenDebugCommandPort: ScreenDebugInspector, TXBatterySource {
    func sendDebugInput(_ input: ScreenInputEventKind) async throws
    func queryRunningFirmwareVersion() async throws -> String
    func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot
}

public enum ScreenDebugCommandError: Error, Sendable, Equatable, LocalizedError {
    case runtimeSuspended
    case unsupportedCapability
    case unavailable
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .runtimeSuspended: "Screen debug input is suspended during maintenance."
        case .unsupportedCapability: "The Screen does not support this debug command."
        case .unavailable: "The Screen debug transport is unavailable."
        case .failed(let detail): detail
        }
    }
}
