import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeDeviceRuntimeCore
@testable import SlashVibeDeviceClient

// Fakes of the six ports for contract tests: record calls, inject stream events, and suspend a specified op.

final class FakeRuntimePort: ScreenRuntimeTransport, @unchecked Sendable {
    let (inboundStream, inboundContinuation) = AsyncStream<ScreenInboundObservation>.makeStream()
    let (connectionStream, connectionContinuation) = AsyncStream<ScreenConnectionState>.makeStream()

    var inboundEvents: AsyncStream<ScreenInboundObservation> { inboundStream }
    var connectionStates: AsyncStream<ScreenConnectionState> { connectionStream }
    var supportsFragmentation = true
    var supportsBidirectionalEvents = true

    private let lock = NSLock()
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var inputCommands: [ScreenInputEventKind] = []
    private(set) var userActionResults: [(USBUserActionResult, EndpointBindingGeneration)] = []
    private(set) var otherDictationResults: [(USBOtherDictationResult, EndpointBindingGeneration)] = []

    func emit(_ state: ScreenConnectionState) {
        connectionContinuation.yield(state)
    }

    func emit(_ observation: ScreenInboundObservation) {
        inboundContinuation.yield(observation)
    }

    func start() async {
        lock.withLock { startCount += 1 }
    }

    func stop() async {
        lock.withLock { stopCount += 1 }
    }

    func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        lock.withLock { inputCommands.append(input) }
    }

    func sendUserActionResult(
        _ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        lock.withLock { userActionResults.append((result, expectedGeneration)) }
    }

    func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        lock.withLock { otherDictationResults.append((result, expectedGeneration)) }
    }
}

final class FakeProjectionTransport: DisplayProjectionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let results: AsyncStream<DisplaySnapshotResult>.Continuation
    private var currentContext: CDCProjectionContext?
    private(set) var publishedFrames: [[ScreenPacketFrame]] = []
    var publishResult: DisplayProjectionReceipt = .submitted
    let snapshotResults: AsyncStream<DisplaySnapshotResult>

    init() {
        (snapshotResults, results) = AsyncStream.makeStream(of: DisplaySnapshotResult.self)
    }

    func bind(context: CDCProjectionContext?) {
        lock.withLock { currentContext = context }
    }

    var hasCurrentProjectionBinding: Bool {
        lock.lock(); defer { lock.unlock() }
        return currentContext != nil
    }

    func currentProjectionContext(
        expectedGeneration: EndpointBindingGeneration
    ) -> CDCProjectionContext? {
        lock.lock(); defer { lock.unlock() }
        guard let currentContext,
              currentContext.binding.generation == expectedGeneration.rawValue else { return nil }
        return currentContext
    }

    func publishProjection(
        _ frames: [ScreenPacketFrame],
        context: CDCProjectionContext
    ) async -> DisplayProjectionReceipt {
        let matches: Bool? = lock.withLock {
            publishedFrames.append(frames)
            return currentContext.map { $0.binding == context.binding }
        }
        return matches == true ? publishResult : .unavailable
    }

    /// Make the device give a result for a snapshot.
    func deliver(_ result: USBSnapshotResult, generation: EndpointBindingGeneration) {
        results.yield(DisplaySnapshotResult(result: result, bindingGeneration: generation))
    }
}

final class FakeSettingsTransport: ScreenSettingsTransport, @unchecked Sendable {
    let (responseStream, responseContinuation) = AsyncStream<ScreenSettingsResponse>.makeStream()
    let (connectionStream, connectionContinuation) = AsyncStream<ScreenConnectionState>.makeStream()

    var settingsResponses: AsyncStream<ScreenSettingsResponse> { responseStream }
    var connectionStates: AsyncStream<ScreenConnectionState> { connectionStream }

    private let lock = NSLock()
    private(set) var commands: [ScreenSettingsCommand] = []
    private(set) var uploads: [(ScreenSoundSlot, Data, UInt32)] = []
    private(set) var clears: [(ScreenSoundSlot, UInt32)] = []
    /// Suspend sendSettingsCommand (for disconnect/timeout tests); the op does not return until resumed.
    var hangCommands = false

    func emit(_ response: ScreenSettingsResponse) {
        responseContinuation.yield(response)
    }

    func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws {
        if hangCommands {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
        }
        lock.withLock { commands.append(command) }
    }

    func uploadSoundAsset(slot: ScreenSoundSlot, pcm: Data, requestID: UInt32) async throws {
        lock.withLock { uploads.append((slot, pcm, requestID)) }
    }

    func clearSoundAsset(slot: ScreenSoundSlot, requestID: UInt32) async throws {
        lock.withLock { clears.append((slot, requestID)) }
    }
}

final class FakeDebugTransport: ScreenDebugTransport, @unchecked Sendable {
    private let lock = NSLock()
    var health = ScreenFirmwareHealthSnapshot(
        bindingGeneration: EndpointBindingGeneration(rawValue: 7), state: "valid",
        pendingVerify: false, runningPartition: "ota_0", configuredPartition: "ota_0",
        recoveryDetected: false)
    var version = "0.3.24"
    var battery = TXBatteryObservation(
        battery: USBTXBattery(
            freshness: .fresh, isValid: true, percent: 64,
            isCharging: false, hasExternalPower: false, ageMilliseconds: 250),
        bindingGeneration: EndpointBindingGeneration(rawValue: 7))
    private(set) var inputCommands: [ScreenInputEventKind] = []
    var inspection = ScreenDebugInspection(
        device: ScreenFirmwareDeviceObservation(
            bindingGeneration: EndpointBindingGeneration(rawValue: 7), applicationName: "slashvibe-screen",
            version: "0.3.24", runningPartition: "ota_0", configuredPartition: "ota_0",
            health: nil, elfSHA256: nil, uiAssets: nil, uiOTASlots: nil),
        mic: nil, input: nil, perf: nil)

    func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot {
        health
    }

    func queryRunningFirmwareVersion() async throws -> String {
        version
    }

    func readTXBattery() async throws -> TXBatteryObservation {
        battery
    }

    func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        lock.withLock { inputCommands.append(input) }
    }

    func inspectScreenDebug() async throws -> ScreenDebugInspection {
        inspection
    }
}

final class FakeFirmwareUpdateSession: FirmwareMaintenanceSession, @unchecked Sendable {
    let (eventStream, eventContinuation) = AsyncStream<FirmwareMaintenanceSessionEvent>.makeStream()

    var events: AsyncStream<FirmwareMaintenanceSessionEvent> { eventStream }
    private let lock = NSLock()
    private var storedRequests: [USBMaintenanceRequest] = []
    private var storedDebugCommands: [String] = []
    private var storedReleaseCount = 0

    var requests: [USBMaintenanceRequest] { lock.withLock { storedRequests } }
    var debugCommands: [String] { lock.withLock { storedDebugCommands } }
    var releaseCount: Int { lock.withLock { storedReleaseCount } }

    func emit(_ event: FirmwareMaintenanceSessionEvent) {
        eventContinuation.yield(event)
    }

    func send(_ request: USBMaintenanceRequest) async throws {
        lock.withLock { storedRequests.append(request) }
    }

    func send(debugCommand: String) async throws {
        lock.withLock { storedDebugCommands.append(debugCommand) }
    }

    func release() async {
        lock.withLock { storedReleaseCount += 1 }
    }
}

final class FakeMaintenanceTransport:
    FirmwareMaintenanceSessionStarter, ScreenFirmwareDeviceInspector, ScreenFirmwareDeviceRestartPort,
    DeviceLightMaintenanceSource, @unchecked Sendable {
    let session = FakeFirmwareUpdateSession()
    private let lock = NSLock()
    private(set) var acquireCount = 0
    private(set) var inspectionCount = 0
    private(set) var restartCount = 0
    var restartError: Error?

    func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession {
        lock.withLock { acquireCount += 1 }
        return session
    }

    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        lock.withLock { inspectionCount += 1 }
        return ScreenFirmwareDeviceObservation(
            bindingGeneration: EndpointBindingGeneration(rawValue: 9), applicationName: "slashvibe-screen",
            version: "0.3.24", runningPartition: "ota_1", configuredPartition: "ota_1",
            health: nil, elfSHA256: nil, uiAssets: nil, uiOTASlots: nil)
    }

    func queryRunningFirmwareVersion() async throws -> String { "0.3.24" }

    func queryControllerUSBStatus() async throws -> ControllerUSBObservation {
        ControllerUSBObservation(connected: true, protocolReady: true)
    }

    func queryMicFirmwareStatus(target: DeviceFirmwareTarget) async throws -> MicFirmwareObservation {
        MicFirmwareObservation(state: 0, detail: 0, nextOffset: 0, maximumChunkSize: 192, revision: 0x01020304)
    }

    func restartCurrentDevice() async throws {
        let failure = lock.withLock {
            restartCount += 1
            return restartError
        }
        if let failure { throw failure }
    }
}

/// Fakes of the direct-connection surfaces outside the port family (LED / tutorial polling / input diagnostics / display channel stream).
final class DeviceRuntimeIPCDirectSurfacesFake: @unchecked Sendable {
    let (inputDiagnosticsStream, inputDiagnosticsContinuation) =
        AsyncStream<ScreenDebugInputDiagnosticsObservation>.makeStream()
    let (displayChannelStream, displayChannelContinuation) =
        AsyncStream<DisplayChannel>.makeStream()

    private let lock = NSLock()
    private(set) var ledRequests: [Bool?] = []
    private(set) var inputDiagnosticsRequests = 0
    var ledObservation = ScreenLEDObservation(
        enabled: true, bindingGeneration: EndpointBindingGeneration(rawValue: 5))

    func requestLED(enabled: Bool?) async throws -> ScreenLEDObservation {
        lock.withLock { ledRequests.append(enabled) }
        return ledObservation
    }

    func requestInputDiagnostics() async throws {
        lock.withLock { inputDiagnosticsRequests += 1 }
    }

    func emitInputDiagnostics(_ observation: ScreenDebugInputDiagnosticsObservation) {
        inputDiagnosticsContinuation.yield(observation)
    }

    func emitDisplayChannel(_ channel: DisplayChannel) {
        displayChannelContinuation.yield(channel)
    }
}

final class FakePluginDisplayService: PluginDisplaySessionLifecycle, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var startCount = 0
    private(set) var submittedFrames: [Data] = []
    private(set) var stopCount = 0
    var startError: (any Error)?

    func startSession() async throws {
        lock.withLock { startCount += 1 }
        if let startError { throw startError }
    }

    func submitFrame(jpeg: Data) async throws {
        lock.withLock { submittedFrames.append(jpeg) }
    }

    func stopSession() async {
        lock.withLock { stopCount += 1 }
    }
}

/// Full assembly for one contract test: fake ports + a real server on a random socket; the client is built by the test itself.
struct DeviceRuntimeIPCContractHarness: Sendable {
    let runtime = FakeRuntimePort()
    let projection = FakeProjectionTransport()
    let settings = FakeSettingsTransport()
    let debug = FakeDebugTransport()
    let maintenance = FakeMaintenanceTransport()
    let pluginDisplay = FakePluginDisplayService()
    let hostDisplayStates = DeviceRuntimeIPCRecordedHostDisplayStates()
    let recordingStates = DeviceRuntimeIPCRecordedRecordingStates()
    let directSurfaces = DeviceRuntimeIPCDirectSurfacesFake()
    let server: DeviceRuntimeIPCServer
    let socketPath: String
    private let directory: URL

    init(
        senderLimits: DeviceRuntimeIPCSender.Limits = .default,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("dr-ipc-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("runtime.sock").path
        var configuration = DeviceRuntimeIPCServer.Configuration(socketPath: path)
        configuration.senderLimits = senderLimits
        configuration.log = log
        self.directory = directory
        self.socketPath = path
        let directSurfaces = directSurfaces
        server = DeviceRuntimeIPCServer(
            ports: DeviceRuntimeIPCServer.Ports(
                runtime: runtime,
                projection: projection,
                settings: settings,
                debug: debug,
                maintenance: maintenance,
                pluginDisplay: pluginDisplay,
                sendHostDisplayState: { [hostDisplayStates] state, generation in
                    hostDisplayStates.record(state, generation)
                },
                sendRecordingState: { [recordingStates] state, generation in
                    recordingStates.record(state, generation)
                },
                requestBoardLED: { enabled in
                    try await directSurfaces.requestLED(enabled: enabled)
                },
                requestInputDiagnostics: {
                    try await directSurfaces.requestInputDiagnostics()
                },
                inputDiagnostics: directSurfaces.inputDiagnosticsStream,
                // In-session input is produced on the runner side; this stand-in has no device surface, an empty stream is enough.
                pluginInputEvents: AsyncStream { $0.finish() },
                displayChannelStates: directSurfaces.displayChannelStream),
            configuration: configuration)
    }

    func start() async throws {
        try await server.start()
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

final class DeviceRuntimeIPCRecordedHostDisplayStates: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var states: [HostDisplayPowerState] = []
    private(set) var generations: [EndpointBindingGeneration] = []

    func record(_ state: HostDisplayPowerState, _ generation: EndpointBindingGeneration) {
        lock.lock()
        states.append(state)
        generations.append(generation)
        lock.unlock()
    }
}

final class DeviceRuntimeIPCRecordedRecordingStates: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var states: [(USBRecordingState, EndpointBindingGeneration)] = []

    func record(_ state: USBRecordingState, _ generation: EndpointBindingGeneration) {
        lock.withLock { states.append((state, generation)) }
    }
}

extension ScreenDeviceInfo {
    static let ipcFixture = ScreenDeviceInfo(
        deviceID: "ipc-fixture", firmwareVersion: "0.3.24", protocolVersion: 1,
        screenWidth: 480, screenHeight: 800, transportKind: .cdc)
}
