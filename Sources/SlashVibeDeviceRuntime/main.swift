import Foundation
import SlashVibeDeviceRuntimeCore
import SlashVibeDomain
import SlashVibeDeviceProtocols

// The host app injects the socket path of this connection with --socket-path <path> (random, directory 0600).
// Single-session lifecycle: exit as soon as the host disconnects, and the host restarts the whole helper with backoff (ADR 0009);
// the device lifecycle is driven by the host through the runtime.start / runtime.stop ops.
// The CLI control plane (screen-ota / screen-debug) is served by this process on a fixed path,
// the business handler is on the host app side, and requests are routed back through IPC.

let arguments = CommandLine.arguments
guard let flagIndex = arguments.firstIndex(of: "--socket-path"),
      arguments.indices.contains(flagIndex + 1) else {
    FileHandle.standardError.write(
        "usage: slashvibe-device-runtime --socket-path <path>\n".data(using: .utf8)!)
    exit(EXIT_FAILURE)
}
let socketPath = arguments[flagIndex + 1]
// Leave a trace at startup: if it crashes during assembly, the log has a starting point corresponding to the host-side signal-exit record.
CDCTransport.runtimeLog("deviceRuntime.helper boot", level: .notice)

final class SessionLifecycle: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var ended = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if ended {
                continuation.resume()
            } else {
                self.continuation = continuation
            }
            lock.unlock()
        }
    }

    func end() {
        lock.lock()
        ended = true
        let target = continuation
        continuation = nil
        lock.unlock()
        target?.resume()
    }
}

let lifecycle = SessionLifecycle()
let transport = CDCTransport()

func makeInputDiagnosticsBridge() -> AsyncStream<ScreenDebugInputDiagnosticsObservation> {
    let (stream, continuation) = AsyncStream<ScreenDebugInputDiagnosticsObservation>.makeStream()
    transport.setInputDiagnosticsHandler { diagnostics, generation in
        continuation.yield(ScreenDebugInputDiagnosticsObservation(
            diagnostics: diagnostics, bindingGeneration: generation))
    }
    return stream
}

// Plugin display session driver: the display mode switches through an address 2 request on the transport, and full-screen images go over vendor bulk.
let pluginDisplayRunner = transport.makePluginDisplayRunner(
    bulkConnectionFactory: { IOKitPluginDisplayBulkConnection() })

let ports = DeviceRuntimeIPCServer.Ports(
    runtime: CDCRuntimeTransport(transport: transport),
    projection: CDCProjectionTransport(transport: transport),
    settings: CDCSettingsTransport(transport: transport),
    debug: CDCDebugTransport(transport: transport),
    maintenance: CDCFirmwareMaintenanceTransport(transport: transport),
    pluginDisplay: pluginDisplayRunner,
    sendHostDisplayState: { state, generation in
        try await transport.sendHostDisplayState(state, expectedGeneration: generation)
    },
    sendRecordingState: { state, generation in
        try await transport.sendRecordingState(state, expectedGeneration: generation)
    },
    requestBoardLED: { enabled in
        try await CDCLEDPort(transport: transport).requestLED(enabled: enabled)
    },
    requestInputDiagnostics: {
        try await transport.requestInputDiagnostics()
    },
    inputDiagnostics: makeInputDiagnosticsBridge(),
    pluginInputEvents: transport.pluginInputEvents,
    displayChannelStates: transport.displayChannelStates)
var configuration = DeviceRuntimeIPCServer.Configuration(socketPath: socketPath)
// IPC session events reuse the device runtime's existing log outlet (devicePlugin category): when the session disconnects
// the display session ends, and evidence from both sides lands in the same filter.
configuration.log = CDCTransport.runtimeLog
configuration.onSessionEnd = { lifecycle.end() }

let server = DeviceRuntimeIPCServer(ports: ports, configuration: configuration)
do {
    try await server.start()
} catch {
    FileHandle.standardError.write(
        "slashvibe-device-runtime: cannot serve \(socketPath): \(error)\n".data(using: .utf8)!)
    exit(EXIT_FAILURE)
}

// CLI control plane: when the lock / socket is held by another SlashVibe process of the same user, it only degrades and does not exit
// (the IPC session is served as usual; CLI-plane ownership goes to the process that arrived first).
// The directory name matches `AppBundleIdentity.supportDirectoryName` of the App; if one is renamed, both must change together.
let controlDirectory = FileManager.default
    .homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support", isDirectory: true)
    .appendingPathComponent("SlashVibe", isDirectory: true)
    .appendingPathComponent("Runtime", isDirectory: true)

func cliForwarder(
    op: DeviceRuntimeIPCOp, failure: @escaping @Sendable (String) -> Data
) -> @Sendable (Data) async -> Data {
    { data in
        do {
            return try await server.sendRequestToHost(op, args: data, timeout: 600) ?? Data()
        } catch {
            return failure(String(describing: error))
        }
    }
}

let otaFailure: @Sendable (String) -> Data = { message in
    (try? JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
        id: nil, ok: false, snapshot: nil,
        error: ScreenFirmwareUpdateControlError(code: "host_unavailable", message: message)))) ?? Data()
}
let debugFailure: @Sendable (String) -> Data = { message in
    (try? JSONEncoder().encode(ScreenDebugControlResponse(
        id: nil, ok: false,
        error: ScreenDebugControlError(code: "host_unavailable", message: message)))) ?? Data()
}

let cliOTA = ScreenFirmwareUpdateControlServer(
    configuration: .init(
        socketURL: controlDirectory.appendingPathComponent("screen-ota.sock", isDirectory: false),
        lockURL: controlDirectory.appendingPathComponent("screen-ota.lock", isDirectory: false)),
    requestProcessor: cliForwarder(op: .cliScreenOta, failure: otaFailure))
let cliDebug = ScreenDebugControlServer(
    socketURL: controlDirectory.appendingPathComponent("screen-debug.sock", isDirectory: false),
    lockURL: controlDirectory.appendingPathComponent("screen-debug.lock", isDirectory: false),
    requestProcessor: cliForwarder(op: .cliScreenDebug, failure: debugFailure))

func reportCLIStartFailure(_ label: String, _ error: any Error) {
    FileHandle.standardError.write(
        "slashvibe-device-runtime: \(label) socket unavailable: \(error)\n".data(using: .utf8)!)
}

let cliTasks: [Task<Void, Never>] = [
    Task.detached {
        do { try await cliOTA.start() } catch { reportCLIStartFailure("screen-ota", error) }
    },
    Task.detached {
        do { try await cliDebug.start() } catch { reportCLIStartFailure("screen-debug", error) }
    },
]

await lifecycle.wait()
for task in cliTasks { task.cancel() }
await cliOTA.stop()
await cliDebug.stop()
exit(EXIT_SUCCESS)
