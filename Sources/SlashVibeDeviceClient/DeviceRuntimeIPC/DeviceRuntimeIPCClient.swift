import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

// MARK: - Client-side op payload bindings

/// Client-side type bindings, peers of the Core-side server glue (the two sides share no code, and compatibility is pinned
/// by contract tests). The binding.source of the projection context does not cross the wire: the client rebuilds it with this connection's
/// proxy identity, and a new proxy after a helper restart invalidates all old contexts.

private struct DeviceRuntimeIPCProjectionContextWire: Codable, Equatable {
    let sessionID: UInt64
    let generation: UInt64
    let deviceInfo: ScreenDeviceInfo
}

private struct DeviceRuntimeIPCSendHostDisplayStateArgs: Codable {
    let state: HostDisplayPowerState
    let expectedGeneration: EndpointBindingGeneration
}

private struct DeviceRuntimeIPCSendUserActionResultArgs: Codable {
    let result: USBUserActionResult
    let expectedGeneration: EndpointBindingGeneration
}

private struct DeviceRuntimeIPCSendOtherDictationResultArgs: Codable {
    let result: USBOtherDictationResult
    let expectedGeneration: EndpointBindingGeneration
}

private struct DeviceRuntimeIPCSendRecordingStateArgs: Codable {
    let state: USBRecordingState
    let expectedGeneration: EndpointBindingGeneration
}

private struct DeviceRuntimeIPCPublishProjectionArgs: Codable {
    let frames: [ScreenPacketFrame]
    let context: DeviceRuntimeIPCProjectionContextWire
}

struct DeviceRuntimeIPCRequestBoardLEDArgs: Codable {
    let enabled: Bool?
}

private struct DeviceRuntimeIPCUploadSoundAssetArgs: Codable {
    let slot: ScreenSoundSlot
    let pcm: Data
    let requestID: UInt32
}

private struct DeviceRuntimeIPCClearSoundAssetArgs: Codable {
    let slot: ScreenSoundSlot
    let requestID: UInt32
}

private struct DeviceRuntimeIPCOTASendRequestArgs: Codable {
    let sessionId: String
    let request: USBMaintenanceRequest
}

private struct DeviceRuntimeIPCOTASendDebugCommandArgs: Codable {
    let sessionId: String
    let command: String
}

private struct DeviceRuntimeIPCPluginDisplaySubmitFrameArgs: Codable {
    let jpeg: Data
}

private enum DeviceRuntimeIPCJSON {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        try? JSONEncoder().encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data?) throws -> T {
        guard let data, let value = try? JSONDecoder().decode(type, from: data) else {
            throw DeviceRuntimeIPCConnectionError.ipc(code: "invalidResult", domainTag: nil, detail: nil)
        }
        return value
    }
}

/// The IPC-layer time limit is a safety net, not the primary timeout mechanism (semantics such as reliable-command retry live inside the helper).
/// Slow ops (audio asset upload, maintenance requests, maintenance sessions, debug sweeps) are relaxed separately.
public struct DeviceRuntimeIPCRequestBudgets: Sendable, Equatable {
    public var general: TimeInterval = 20
    public var uploadSoundAsset: TimeInterval = 300
    public var acquireSession: TimeInterval = 60
    public var otaSendRequest: TimeInterval = 60
    public var inspectScreenDebug: TimeInterval = 60

    public init(
        general: TimeInterval = 20,
        uploadSoundAsset: TimeInterval = 300,
        acquireSession: TimeInterval = 60,
        otaSendRequest: TimeInterval = 60,
        inspectScreenDebug: TimeInterval = 60
    ) {
        self.general = general
        self.uploadSoundAsset = uploadSoundAsset
        self.acquireSession = acquireSession
        self.otaSendRequest = otaSendRequest
        self.inspectScreenDebug = inspectScreenDebug
    }

    public static let fallback = DeviceRuntimeIPCRequestBudgets()
}

// MARK: - Six-port implementation

/// Runtime lifecycle memo: after a helper restart the client replays `runtime.start`,
/// restoring the device lifecycle state the host has driven (ADR 0009 "Lifecycle is bound to the host; no resident service").
final class DeviceRuntimeIPCLifecycleMemo: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false

    func load() -> Bool {
        lock.withLock { started }
    }

    func store(_ value: Bool) {
        lock.withLock { started = value }
    }
}

public struct DeviceRuntimeIPCRuntimeTransport: ScreenRuntimeTransport, Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets
    let lifecycleMemo: DeviceRuntimeIPCLifecycleMemo

    public var inboundEvents: AsyncStream<ScreenInboundObservation> {
        connection.inboundEvents.subscribe(.bufferingOldest(1024))
    }

    public var connectionStates: AsyncStream<ScreenConnectionState> {
        connection.connectionStates.subscribe(.bufferingNewest(1))
    }

    public var supportsFragmentation: Bool {
        connection.capabilityBox.load()?.supportsFragmentation ?? false
    }

    public var supportsBidirectionalEvents: Bool {
        connection.capabilityBox.load()?.supportsBidirectionalEvents ?? false
    }

    public func start() async {
        _ = try? await connection.request(
            DeviceRuntimeIPCOp.runtimeStart.rawValue, args: nil, timeout: budgets.general)
        lifecycleMemo.store(true)
    }

    public func stop() async {
        _ = try? await connection.request(
            DeviceRuntimeIPCOp.runtimeStop.rawValue, args: nil, timeout: budgets.general)
        lifecycleMemo.store(false)
    }

    public func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.runtimeSendInputCommand.rawValue,
            args: DeviceRuntimeIPCJSON.encode(input),
            timeout: budgets.general)
    }

    public func sendUserActionResult(
        _ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.runtimeSendUserActionResult.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCSendUserActionResultArgs(
                result: result, expectedGeneration: expectedGeneration)),
            timeout: budgets.general)
    }

    public func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.runtimeSendOtherDictationResult.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCSendOtherDictationResultArgs(
                result: result, expectedGeneration: expectedGeneration)),
            timeout: budgets.general)
    }

    public func sendRecordingState(
        _ state: USBRecordingState, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.runtimeSendRecordingState.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCSendRecordingStateArgs(
                state: state, expectedGeneration: expectedGeneration)),
            timeout: budgets.general)
    }
}

public struct DeviceRuntimeIPCProjectionTransport: DisplayProjectionTransport, Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets
    /// Proxy identity: the client-side stand-in for binding.source, with the same lifecycle as this connection.
    let proxySource: ObjectIdentifier

    public var hasCurrentProjectionBinding: Bool {
        connection.capabilityBox.load()?.hasCurrentProjectionBinding ?? false
    }

    /// Port methods are synchronous reads; IPC emulates them with a blocking bridge (a local socket round trip is microseconds, 2 s safety net,
    /// timeout/disconnect returns nil — the same semantics as "no current binding" in-process).
    public func currentProjectionContext(
        expectedGeneration: EndpointBindingGeneration
    ) -> CDCProjectionContext? {
        final class ResultBox: @unchecked Sendable {
            var value: CDCProjectionContext?
        }
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        let connection = connection
        let proxySource = proxySource
        Task.detached(priority: .userInitiated) {
            defer { semaphore.signal() }
            guard let result = try? await connection.request(
                DeviceRuntimeIPCOp.projectionCurrentProjectionContext.rawValue,
                args: DeviceRuntimeIPCJSON.encode(expectedGeneration),
                timeout: 2) else { return }
            guard let wire = try? DeviceRuntimeIPCJSON.decode(
                DeviceRuntimeIPCProjectionContextWire.self, from: result) else { return }
            box.value = CDCProjectionContext(
                binding: CDCSessionBinding(
                    source: proxySource, sessionID: wire.sessionID, generation: wire.generation),
                deviceInfo: wire.deviceInfo)
        }
        guard semaphore.wait(timeout: .now() + 2.5) == .success else { return nil }
        return box.value
    }

    public var snapshotResults: AsyncStream<DisplaySnapshotResult> {
        connection.projectionResults.subscribe(.bufferingOldest(256))
    }

    public func publishProjection(
        _ frames: [ScreenPacketFrame],
        context: CDCProjectionContext
    ) async -> DisplayProjectionReceipt {
        let args = DeviceRuntimeIPCPublishProjectionArgs(
            frames: frames,
            context: DeviceRuntimeIPCProjectionContextWire(
                sessionID: context.binding.sessionID,
                generation: context.binding.generation,
                deviceInfo: context.deviceInfo))
        guard let result = try? await connection.request(
            DeviceRuntimeIPCOp.projectionPublishProjection.rawValue,
            args: DeviceRuntimeIPCJSON.encode(args),
            timeout: budgets.general) else { return .unavailable }
        return (try? DeviceRuntimeIPCJSON.decode(DisplayProjectionReceipt.self, from: result)) ?? .unavailable
    }
}

/// IPC client surface of the plugin display session (`pluginDisplay.*` ops). The response to submitFrame comes back only after the
/// runtime-side bulk write completes, and the App side drives latest-wins admission
/// with the response arriving as the "write complete" signal.
public struct DeviceRuntimeIPCPluginDisplayTransport: Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets

    /// Returns after the device enters streaming; throws if the device is not in the loop, in maintenance, or has not completed the switch.
    public func startSession() async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.pluginDisplayStartSession.rawValue,
            args: nil,
            timeout: budgets.general)
    }

    public func submitFrame(jpeg: Data) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.pluginDisplaySubmitFrame.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCPluginDisplaySubmitFrameArgs(jpeg: jpeg)),
            timeout: budgets.general)
    }

    public func stopSession() async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.pluginDisplayStopSession.rawValue,
            args: nil,
            timeout: budgets.general)
    }
}

public struct DeviceRuntimeIPCSettingsTransport: ScreenSettingsTransport, Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets

    public var settingsResponses: AsyncStream<ScreenSettingsResponse> {
        connection.settingsResponses.subscribe(.bufferingOldest(256))
    }

    public var connectionStates: AsyncStream<ScreenConnectionState> {
        connection.connectionStates.subscribe(.bufferingNewest(1))
    }

    public func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.settingsSendSettingsCommand.rawValue,
            args: DeviceRuntimeIPCJSON.encode(command),
            timeout: budgets.general)
    }

    public func uploadSoundAsset(slot: ScreenSoundSlot, pcm: Data, requestID: UInt32) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.settingsUploadSoundAsset.rawValue,
            args: DeviceRuntimeIPCJSON.encode(
                DeviceRuntimeIPCUploadSoundAssetArgs(slot: slot, pcm: pcm, requestID: requestID)),
            timeout: budgets.uploadSoundAsset)
    }

    public func clearSoundAsset(slot: ScreenSoundSlot, requestID: UInt32) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.settingsClearSoundAsset.rawValue,
            args: DeviceRuntimeIPCJSON.encode(
                DeviceRuntimeIPCClearSoundAssetArgs(slot: slot, requestID: requestID)),
            timeout: budgets.general)
    }
}

public struct DeviceRuntimeIPCDebugTransport: ScreenDebugTransport, Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets

    public func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot {
        try DeviceRuntimeIPCJSON.decode(
            ScreenFirmwareHealthSnapshot.self,
            from: try await connection.request(
                DeviceRuntimeIPCOp.debugQueryRunningFirmwareHealth.rawValue,
                args: nil, timeout: budgets.general))
    }

    public func queryRunningFirmwareVersion() async throws -> String {
        try DeviceRuntimeIPCJSON.decode(
            String.self,
            from: try await connection.request(
                DeviceRuntimeIPCOp.debugQueryRunningFirmwareVersion.rawValue,
                args: nil, timeout: budgets.general))
    }

    public func readTXBattery() async throws -> TXBatteryObservation {
        try DeviceRuntimeIPCJSON.decode(
            TXBatteryObservation.self,
            from: try await connection.request(
                DeviceRuntimeIPCOp.debugReadTXBattery.rawValue,
                args: nil, timeout: budgets.general))
    }

    public func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.debugSendInputCommand.rawValue,
            args: DeviceRuntimeIPCJSON.encode(input),
            timeout: budgets.general)
    }

    public func inspectScreenDebug() async throws -> ScreenDebugInspection {
        try DeviceRuntimeIPCJSON.decode(
            ScreenDebugInspection.self,
            from: try await connection.request(
                DeviceRuntimeIPCOp.debugInspectScreenDebug.rawValue,
                args: nil, timeout: budgets.inspectScreenDebug))
    }
}

public struct DeviceRuntimeIPCFirmwareMaintenanceTransport:
    FirmwareMaintenanceSessionStarter, ScreenFirmwareDeviceInspector, ScreenFirmwareDeviceRestartPort,
    DeviceLightMaintenanceSource, Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets

    public func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession {
        let sessionId = try DeviceRuntimeIPCJSON.decode(
            String.self,
            from: try await connection.request(
                DeviceRuntimeIPCOp.maintenanceAcquireSession.rawValue,
                args: nil, timeout: budgets.acquireSession))
        return DeviceRuntimeIPCFirmwareMaintenanceSession(connection: connection, sessionId: sessionId, budgets: budgets)
    }

    public func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        do {
            return try DeviceRuntimeIPCJSON.decode(
                ScreenFirmwareDeviceObservation.self,
                from: try await connection.request(
                    DeviceRuntimeIPCOp.maintenanceInspectCurrentDevice.rawValue,
                    args: nil, timeout: budgets.general))
        } catch {
            throw DeviceRuntimeIPCClientMapping.map(error, to: ScreenFirmwareDeviceInspectionError.self)
        }
    }

    public func queryRunningFirmwareVersion() async throws -> String {
        do {
            return try DeviceRuntimeIPCJSON.decode(
                String.self,
                from: try await connection.request(
                    DeviceRuntimeIPCOp.maintenanceQueryRunningFirmwareVersion.rawValue,
                    args: nil, timeout: budgets.general))
        } catch {
            throw DeviceRuntimeIPCClientMapping.map(error, to: ScreenFirmwareDeviceInspectionError.self)
        }
    }

    public func queryControllerUSBStatus() async throws -> ControllerUSBObservation {
        do {
            return try DeviceRuntimeIPCJSON.decode(
                ControllerUSBObservation.self,
                from: try await connection.request(
                    DeviceRuntimeIPCOp.maintenanceQueryControllerUSB.rawValue,
                    args: nil, timeout: budgets.general))
        } catch {
            throw DeviceRuntimeIPCClientMapping.map(error, to: ControllerUSBCheckError.self)
        }
    }

    public func queryMicFirmwareStatus(target: DeviceFirmwareTarget) async throws -> MicFirmwareObservation {
        do {
            return try DeviceRuntimeIPCJSON.decode(
                MicFirmwareObservation.self,
                from: try await connection.request(
                    DeviceRuntimeIPCOp.maintenanceQueryMicStatus.rawValue,
                    args: DeviceRuntimeIPCJSON.encode(target), timeout: budgets.general))
        } catch {
            throw DeviceRuntimeIPCClientMapping.map(error, to: MicFirmwareTransportError.self)
        }
    }

    public func restartCurrentDevice() async throws {
        do {
            _ = try await connection.request(
                DeviceRuntimeIPCOp.maintenanceRestartCurrentDevice.rawValue,
                args: nil, timeout: budgets.general)
        } catch {
            throw DeviceRuntimeIPCClientMapping.map(error, to: ScreenFirmwareDeviceRestartError.self)
        }
    }
}

// MARK: - Direct-connection surfaces outside the port family (LED / tutorial polling)

/// IPC implementation of LED control; the domainTag → `ScreenLEDError` mapping follows the same rule as
/// the Core-side `CDCLEDPort` mapping of CDCTransportError.
public struct DeviceRuntimeIPCLEDPort: ScreenLEDPort, Sendable {
    let connection: DeviceRuntimeIPCConnection
    let budgets: DeviceRuntimeIPCRequestBudgets

    public func requestLED(enabled: Bool?) async throws -> ScreenLEDObservation {
        do {
            return try DeviceRuntimeIPCJSON.decode(
                ScreenLEDObservation.self,
                from: try await connection.request(
                    DeviceRuntimeIPCOp.debugRequestBoardLED.rawValue,
                    args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCRequestBoardLEDArgs(enabled: enabled)),
                    timeout: budgets.general))
        } catch let error as DeviceRuntimeIPCConnectionError {
            // Disconnect / timeout is device-side semantics within the port family, not an IPC fault.
            switch error {
            case .connClosed: throw ScreenLEDError.disconnected
            case .timeout: throw ScreenLEDError.timeout
            default: throw ScreenLEDError.transportFailure(String(describing: error))
            }
        } catch {
            throw DeviceRuntimeIPCClientMapping.map(error, to: ScreenLEDError.self)
        }
    }
}

// MARK: - OTA session

public struct DeviceRuntimeIPCFirmwareMaintenanceSession: FirmwareMaintenanceSession, Sendable {
    public let events: AsyncStream<FirmwareMaintenanceSessionEvent>
    private let connection: DeviceRuntimeIPCConnection
    private let sessionId: String
    private let budgets: DeviceRuntimeIPCRequestBudgets

    fileprivate init(connection: DeviceRuntimeIPCConnection, sessionId: String, budgets: DeviceRuntimeIPCRequestBudgets) {
        self.connection = connection
        self.sessionId = sessionId
        self.budgets = budgets
        let upstream = connection.firmwareSessionEvents.subscribe(.bufferingOldest(256))
        let identifier = sessionId
        events = AsyncStream(bufferingPolicy: .bufferingOldest(256)) { continuation in
            let task = Task {
                for await carrier in upstream where carrier.sessionId == identifier {
                    continuation.yield(carrier.event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func send(_ request: USBMaintenanceRequest) async throws {
        // One request including the request header is at most 519 bytes and needs no chunking.
        _ = try await connection.request(
            DeviceRuntimeIPCOp.otaSessionSendRequest.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCOTASendRequestArgs(
                sessionId: sessionId, request: request)),
            timeout: budgets.otaSendRequest)
    }

    public func send(debugCommand: String) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.otaSessionSendDebugCommand.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCOTASendDebugCommandArgs(
                sessionId: sessionId, command: debugCommand)),
            timeout: budgets.otaSendRequest)
    }

    public func release() async {
        _ = try? await connection.request(
            DeviceRuntimeIPCOp.otaSessionRelease.rawValue,
            args: DeviceRuntimeIPCJSON.encode(sessionId),
            timeout: budgets.general)
    }
}

// MARK: - Error mapping

enum DeviceRuntimeIPCClientMapping {
    /// domainTag → Domain errors the Application catches by type; the rest are thrown as-is
    /// (port families that the Application does not catch by case keep a generic error shape).
    static func map<T: Error>(_ error: Error, to type: T.Type) -> Error {
        guard case let DeviceRuntimeIPCConnectionError.ipc(_, domainTag, detail) = error,
              let tag = domainTag else { return error }
        let payload = detail ?? ""
        switch type {
        case is ScreenFirmwareDeviceInspectionError.Type:
            switch tag {
            case "deviceNotReady": return ScreenFirmwareDeviceInspectionError.deviceNotReady
            case "maintenanceActive": return ScreenFirmwareDeviceInspectionError.maintenanceActive
            case "inspectionAlreadyInProgress":
                return ScreenFirmwareDeviceInspectionError.inspectionAlreadyInProgress
            case "responseTimeout": return ScreenFirmwareDeviceInspectionError.responseTimeout
            case "bindingChanged": return ScreenFirmwareDeviceInspectionError.bindingChanged
            case "writeFailed": return ScreenFirmwareDeviceInspectionError.writeFailed(payload)
            default: return error
            }
        case is ScreenFirmwareDeviceRestartError.Type:
            switch tag {
            case "deviceNotReady": return ScreenFirmwareDeviceRestartError.deviceNotReady
            case "maintenanceActive": return ScreenFirmwareDeviceRestartError.maintenanceActive
            case "operationAlreadyInProgress":
                return ScreenFirmwareDeviceRestartError.operationAlreadyInProgress
            case "responseTimeout": return ScreenFirmwareDeviceRestartError.responseTimeout
            case "bindingChanged": return ScreenFirmwareDeviceRestartError.bindingChanged
            case "writeFailed": return ScreenFirmwareDeviceRestartError.writeFailed(payload)
            default: return error
            }
        case is ScreenLEDError.Type:
            // The mapping rule is aligned with the Core-side CDCLEDPort (runtimeSuspended/maintenanceSessionBusy
            // → busy; notConnected/staleWrite/maintenanceSessionReleased → disconnected).
            switch tag {
            case "runtimeSuspended", "maintenanceSessionBusy": return ScreenLEDError.busy
            case "notConnected", "staleWrite", "maintenanceSessionReleased":
                return ScreenLEDError.disconnected
            case "unsupportedCapability": return ScreenLEDError.unsupported
            case "invalidResponse": return ScreenLEDError.invalidResponse
            case "timeout", "responseTimeout": return ScreenLEDError.timeout
            case "cancelled": return ScreenLEDError.cancelled
            case "deviceFailure": return ScreenLEDError.deviceFailure(payload)
            default: return ScreenLEDError.transportFailure(payload)
            }
        case is ControllerUSBCheckError.Type:
            // runtimeSuspended = the install-time maintenance session is active; the inspection path presents it as unavailable.
            switch tag {
            case "notConnected": return ControllerUSBCheckError.notConnected
            case "timeout": return ControllerUSBCheckError.timeout
            case "runtimeSuspended", "maintenanceSessionBusy":
                return ControllerUSBCheckError.unavailable("Screen firmware maintenance is active.")
            case "invalidResponse": return ControllerUSBCheckError.invalidResponse
            default: return ControllerUSBCheckError.unavailable(payload)
            }
        case is MicFirmwareTransportError.Type:
            // runtimeSuspended = the install-time maintenance session is active; notConnected = the Screen link is not ready.
            switch tag {
            case "timeout": return MicFirmwareTransportError.timeout
            case "unsupportedCapability": return MicFirmwareTransportError.unsupportedCapability
            case "runtimeSuspended", "maintenanceSessionBusy":
                return MicFirmwareTransportError.unavailable("Screen firmware maintenance is active.")
            case "notConnected":
                return MicFirmwareTransportError.disconnected("Screen is not connected.")
            case "unavailable": return MicFirmwareTransportError.unavailable(payload)
            case "disconnected": return MicFirmwareTransportError.disconnected(payload)
            case "deviceRejected": return MicFirmwareTransportError.deviceRejected(payload)
            case "unexpectedResponse": return MicFirmwareTransportError.unexpectedResponse(payload)
            default: return MicFirmwareTransportError.unavailable(payload)
            }
        default:
            return error
        }
    }
}

// MARK: - Facade

/// Six-port IPC client. Ports and streams stay stable across helper restarts (consumers hold references that are not swapped out),
/// reconnect is driven by `reconnect(socketPath:)` or the supervisor; a helper crash is equivalent to a device disconnect.
public final class DeviceRuntimeIPCClient: ScreenInputDiagnosticsPort, DevicePluginInputSource, Sendable {
    private final class ProxyToken: Sendable {}

    public let runtime: DeviceRuntimeIPCRuntimeTransport
    public let projection: DeviceRuntimeIPCProjectionTransport
    public let settings: DeviceRuntimeIPCSettingsTransport
    public let debug: DeviceRuntimeIPCDebugTransport
    public let maintenance: DeviceRuntimeIPCFirmwareMaintenanceTransport
    public let pluginDisplay: DeviceRuntimeIPCPluginDisplayTransport
    public let boardLED: DeviceRuntimeIPCLEDPort
    private let connection: DeviceRuntimeIPCConnection
    private let budgets: DeviceRuntimeIPCRequestBudgets
    private let lifecycleMemo: DeviceRuntimeIPCLifecycleMemo

    /// Input diagnostics observation stream; the device reports only after `requestInputDiagnostics()`, with no steady-state traffic.
    public var inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation> {
        connection.inputDiagnostics.subscribe(.bufferingOldest(256))
    }

    /// Keys and joystick of the device during streaming: derived by the device runtime from the input state reports at address 1 and emitted only during this period;
    /// forwarded via the current device endpoint to the on-screen service's input routing, in order, one by one.
    public var pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent> {
        connection.pluginInputEvents.subscribe(.bufferingOldest(256))
    }

    /// Stream of the device's current display channel (delivered after edge detection, so a value is a change: monitor or plugin); for display source
    /// state awareness, latest-wins — a new subscriber immediately gets the most recent channel.
    public var displayChannelStates: AsyncStream<DisplayChannel> {
        connection.displayChannelStates.subscribe(.bufferingNewest(1))
    }

    /// Idle construction: ports are built first, and the connection is established by `connect(socketPath:)` or the supervisor
    /// (when the supervisor restarts the helper, reconnect does not swap port objects).
    public init(
        budgets: DeviceRuntimeIPCRequestBudgets = .fallback,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        let connection = DeviceRuntimeIPCConnection(log: log)
        let proxySource = ObjectIdentifier(ProxyToken())
        let lifecycleMemo = DeviceRuntimeIPCLifecycleMemo()
        self.connection = connection
        self.budgets = budgets
        self.lifecycleMemo = lifecycleMemo
        runtime = DeviceRuntimeIPCRuntimeTransport(
            connection: connection, budgets: budgets, lifecycleMemo: lifecycleMemo)
        projection = DeviceRuntimeIPCProjectionTransport(connection: connection, budgets: budgets, proxySource: proxySource)
        settings = DeviceRuntimeIPCSettingsTransport(connection: connection, budgets: budgets)
        debug = DeviceRuntimeIPCDebugTransport(connection: connection, budgets: budgets)
        maintenance = DeviceRuntimeIPCFirmwareMaintenanceTransport(connection: connection, budgets: budgets)
        pluginDisplay = DeviceRuntimeIPCPluginDisplayTransport(connection: connection, budgets: budgets)
        boardLED = DeviceRuntimeIPCLEDPort(connection: connection, budgets: budgets)
    }

    @discardableResult
    public func connect(
        socketPath: String? = nil, client: String = "slashvibe-mac"
    ) async throws -> DeviceRuntimeIPCCapabilities {
        if let socketPath {
            try await connection.attach(socketPath: socketPath)
        }
        let capabilities = try await connection.handshake(
            client: client, timeout: budgets.general)
        await replayRuntimeStartIfMemoed()
        return capabilities
    }

    /// Reconnect entry after a helper restart: the same convergence path as `connect` (re-handshake + lifecycle replay).
    @discardableResult
    public func reconnect(socketPath: String, client: String = "slashvibe-mac") async throws -> DeviceRuntimeIPCCapabilities {
        try await connect(socketPath: socketPath, client: client)
    }

    /// On session establishment the host-driven device lifecycle is restored: the helper is stateless (first connect and crash restart
    /// are isomorphic), and the `runtime.start` source of truth is memoized on this side. The host's start request may precede session establishment
    /// (the supervisor launching the helper runs concurrently with the coordinator starting; on a path with no session the request fails immediately,
    /// the failure is swallowed by `try?` leaving only the memo), and this replay converges it uniformly.
    private func replayRuntimeStartIfMemoed() async {
        guard lifecycleMemo.load() else { return }
        _ = try? await connection.request(
            DeviceRuntimeIPCOp.runtimeStart.rawValue, args: nil, timeout: budgets.general)
    }

    /// Direct runtime call surface outside the port family (the sending end of HostStateRelay).
    public func sendHostDisplayState(
        _ state: HostDisplayPowerState, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.runtimeSendHostDisplayState.rawValue,
            args: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCSendHostDisplayStateArgs(
                state: state, expectedGeneration: expectedGeneration)),
            timeout: budgets.general)
    }

    // MARK: Tutorial polling

    public func requestInputDiagnostics() async throws {
        _ = try await connection.request(
            DeviceRuntimeIPCOp.debugRequestInputDiagnostics.rawValue,
            args: nil, timeout: budgets.general)
    }

    // MARK: CLI control surface reverse registration (the helper serves the socket on the original fixed path; the handler is in this process)

    public func setScreenOTAHandler(
        _ handler: @escaping @Sendable (ScreenFirmwareUpdateControlRequest) async -> ScreenFirmwareUpdateControlResponse
    ) async {
        await connection.setReverseHandler(op: DeviceRuntimeIPCOp.cliScreenOta.rawValue) { args in
            guard let args else { throw DeviceRuntimeIPCError(code: .invalidPayload) }
            return try JSONEncoder().encode(
                await handler(try JSONDecoder().decode(ScreenFirmwareUpdateControlRequest.self, from: args)))
        }
    }

    public func setScreenDebugHandler(
        _ handler: @escaping @Sendable (ScreenDebugControlRequest) async -> ScreenDebugControlResponse
    ) async {
        await connection.setReverseHandler(op: DeviceRuntimeIPCOp.cliScreenDebug.rawValue) { args in
            guard let args else { throw DeviceRuntimeIPCError(code: .invalidPayload) }
            return try JSONEncoder().encode(
                await handler(try JSONDecoder().decode(ScreenDebugControlRequest.self, from: args)))
        }
    }

    public func shutdown() async {
        await connection.shutdown()
    }
}
