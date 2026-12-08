import Foundation
import ImageIO
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

// The official SDK passes on a real host: the two client libraries connect directly to the App's connection server; in-repo plugins and templates are launched through real process hosting and
// engine resolution. The client's own timing behavior is pinned by sdk/node/test/library.test.js (the same test drives both libraries),
// and here only the aspect against the real host is pinned. Contract: sdk/docs/protocol.md, sdk/docs/process.md.

private struct ConformanceError: Error {
    let message: String
}

/// Waits until the condition holds or times out; on timeout records an issue at the call site and returns false.
private func eventually(
    timeout: TimeInterval = 5,
    sourceLocation: SourceLocation = #_sourceLocation,
    until condition: @escaping @Sendable () -> Bool
) async -> Bool {
    await eventuallyHolds(timeout: .seconds(timeout), sourceLocation: sourceLocation) { condition() }
}

private func waitFor(
    timeout: TimeInterval = 5,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @escaping @Sendable () async -> Bool
) async -> Bool {
    await eventuallyHolds(timeout: .seconds(timeout), sourceLocation: sourceLocation, condition)
}

actor EventLog<Element> {
    private(set) var elements: [Element] = []

    func collect(_ stream: AsyncStream<Element>) {
        Task {
            for await element in stream {
                append(element)
            }
        }
    }

    private func append(_ element: Element) {
        elements.append(element)
    }

    func mark() -> Int {
        elements.count
    }

    func first(after mark: Int, where matches: @Sendable (Element) -> Bool) -> Element? {
        elements.dropFirst(mark).first(where: matches)
    }
}

/// The Swift side of the same line protocol as sdk/node/test/helpers/driver-host.js: the driver process receives JSON lines and replies with event lines prefixed `@@sv `.
private final class Driver: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let error = Pipe()
    private var pending: [Bool: Data] = [false: Data(), true: Data()]
    private var events: [[String: Any]] = []
    private var lines: [String] = []
    private var nextID = 0
    private var exitStatus: Int32?

    init(command: [String], environment: [String: String]) throws {
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, injected in injected }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        process.terminationHandler = { [weak self] finished in
            self?.noteExit(finished.terminationStatus)
        }
        try process.run()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, stderr: false)
        }
        error.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, stderr: true)
        }
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        error.fileHandleForReading.readabilityHandler = nil
    }

    var isRunning: Bool { process.isRunning }

    func mark() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return events.count
    }

    func event(_ name: String, after mark: Int) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        return events.dropFirst(mark).first { $0["event"] as? String == name }
    }

    /// The last few lines the plugin wrote to stdout and stderr itself, going into the failure report.
    func outputTail(_ count: Int) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(lines.suffix(count))
    }

    /// Exit status code; if the process has not exited, wait a while, and return nil if it still has not exited.
    func exited(timeout: TimeInterval, sourceLocation: SourceLocation = #_sourceLocation) async -> Int32? {
        _ = await eventually(timeout: timeout, sourceLocation: sourceLocation) { [weak self] in
            self?.readExitStatus() != nil
        }
        return readExitStatus()
    }

    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(1)
        // wait-exempt: waits up to a second for the terminated child process to exit, then kills it with SIGKILL.
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    func send(_ command: [String: Any], sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var command = command
        let (id, mark) = reserveCommandID()
        command["id"] = id
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: command) + Data([0x0A]))
        let processed = await eventually(sourceLocation: sourceLocation) { [weak self] in
            self?.event("ack", after: mark)?["value"] as? Int == id
        }
        guard processed else {
            throw ConformanceError(message: "the driver did not process \(command["cmd"] ?? "") \(command["path"] ?? "")")
        }
    }

    private func reserveCommandID() -> (id: Int, mark: Int) {
        lock.lock()
        defer { lock.unlock() }
        nextID += 1
        return (nextID, events.count)
    }

    private func readExitStatus() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus
    }

    private func noteExit(_ status: Int32) {
        lock.lock()
        exitStatus = status
        lock.unlock()
    }

    private func consume(_ data: Data, stderr: Bool) {
        lock.lock()
        defer { lock.unlock() }
        pending[stderr]?.append(data)
        while let newline = pending[stderr]?.firstIndex(of: 0x0A) {
            let line = pending[stderr]!.subdata(in: 0..<newline)
            pending[stderr] = Data(pending[stderr]!.dropFirst(newline + 1))
            take(String(decoding: line, as: UTF8.self), stderr: stderr)
        }
    }

    private func take(_ line: String, stderr: Bool) {
        if !stderr, line.hasPrefix("@@sv "), let data = line.dropFirst(5).data(using: .utf8),
           let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            events.append(event)
        } else {
            lines.append((stderr ? "stderr: " : "stdout: ") + line)
        }
    }
}

/// The real connection server and process hosting, plus the collection of their various events.
private final class Host: @unchecked Sendable {
    let server: DevicePluginLinkServer
    let pluginID: String
    let connections = EventLog<DevicePluginConnectionEvent>()
    let controls = EventLog<DevicePluginControlEvent>()
    let frames = EventLog<DevicePluginFrameEvent>()
    let speakers = EventLog<DevicePluginSpeakerPCMEvent>()
    let exits = EventLog<DevicePluginExitEvent>()
    let output = EventLog<DevicePluginOutputEvent>()
    private let processHost = DevicePluginProcessHost()

    /// Heartbeat compressed to a 1 s interval and 2 s timeout: multiple rounds of ping being answered can be observed within one case.
    init(pluginID: String) {
        self.pluginID = pluginID
        server = DevicePluginLinkServer(configuration: .init(
            heartbeatIntervalSeconds: 1,
            heartbeatTimeoutSeconds: 2))
    }

    func start() async throws -> DevicePluginLinkEndpoint {
        await connections.collect(await server.makeConnectionEventsStream())
        await controls.collect(server.controlEvents)
        await frames.collect(server.frameEvents)
        await speakers.collect(server.speakerPCMEvents)
        await exits.collect(processHost.exitEvents)
        await output.collect(processHost.outputEvents)
        _ = try await server.start()
        guard let endpoint = await server.admit(pluginID: pluginID) else {
            throw ConformanceError(message: "the server admitted no endpoint for \(pluginID)")
        }
        return endpoint
    }

    /// Consistent with the environment injected when the App launches a plugin (`PluginLinkAccessPoint.environment` plus the engine PATH).
    static func environment(endpoint: DevicePluginLinkEndpoint, configFile: String, dataDirectory: String,
                            path: String) -> [String: String] {
        var environment = PluginLinkAccessPoint(
            webSocketURL: endpoint.webSocketURL,
            token: endpoint.token,
            configFileURL: configFile,
            language: "en",
            dataDirectory: dataDirectory).environment
        environment["PATH"] = path
        return environment
    }

    func launch(plugin: DiscoveredDevicePlugin, command: DevicePluginLaunchCommand, environment: [String: String]) async throws {
        _ = try await processHost.launch(plugin: plugin, command: command, environment: environment)
    }

    func kill(_ pluginID: String) async {
        await processHost.forceTerminate(pluginID: pluginID)
    }

    func stop() async {
        await server.stop()
    }
}

/// A temporary directory per case: the configuration file directory and the data directory.
struct Sandbox {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("sv-sdk-conformance-\(UUID().uuidString)", isDirectory: true)
    let configDirectory: URL
    let dataDirectory: URL

    init() throws {
        configDirectory = root.appendingPathComponent("config", isDirectory: true)
        dataDirectory = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Configuration file for the driver process: an empty object.
    func emptyConfigFile() throws -> String {
        let file = configDirectory.appendingPathComponent("driver.json", isDirectory: false)
        try Data("{}".utf8).write(to: file)
        return file.path
    }
}

@Suite(.serialized)
struct PluginSDKConformanceTests {
    // Tests/SlashVibeLogicTests/DevicePlugins/Integration/<this file>: five levels up is the repository root
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    // MARK: - Prerequisites

    /// `node` is looked up through the host's own engine resolver, and the search path takes the test process's PATH.
    private static func nodeExecutable() async -> String? {
        let resolver = Self.makeResolver()
        guard case .resolved(let path) = await resolver.resolve(DevicePluginEngineRequirement(kind: .node)) else {
            return nil
        }
        return path
    }

    private static let swiftCompilerAvailable: Bool = {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", "swiftc"]
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return false
        }
        finished.wait()
        return process.terminationStatus == 0
    }()

    private static func makeResolver() -> DevicePluginEngineResolver {
        DevicePluginEngineResolver(
            searchPathOverride: ProcessInfo.processInfo.environment["PATH"],
            fallbackDirectories: [])
    }

    /// Starts the server and launches the driver process. The handshake is left to the case itself: some cases need to take the event position first.
    private func start(
        _ command: [String],
        pluginID: String,
        sandbox: Sandbox
    ) async throws -> (Host, Driver) {
        let host = Host(pluginID: pluginID)
        let endpoint = try await host.start()
        let driver = try Driver(
            command: command,
            environment: Host.environment(
                endpoint: endpoint,
                configFile: try sandbox.emptyConfigFile(),
                dataDirectory: sandbox.dataDirectory.path,
                path: ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"))
        return (host, driver)
    }

    private static func nodeDriverCommand() async throws -> [String] {
        guard let node = await nodeExecutable() else {
            throw ConformanceError(message: "node is not on the PATH")
        }
        return [node, repoRoot.appendingPathComponent("sdk/node/test/helpers/driver.js").path]
    }

    private static func swiftDriverCommand(in sandbox: Sandbox) async throws -> [String] {
        let executable = sandbox.root.appendingPathComponent("swift-driver", isDirectory: false)
        let sdk = repoRoot.appendingPathComponent("sdk/swift", isDirectory: true)
        try await runTool("/usr/bin/xcrun", [
            "swiftc", "-O",
            sdk.appendingPathComponent("PluginLinkClient.swift").path,
            sdk.appendingPathComponent("tests/ConformanceMain.swift").path,
            "-o", executable.path,
        ])
        return [executable.path]
    }

    /// Waiting for the child process to exit relies only on `terminationHandler`, which must be installed before `run()`: `waitUntilExit()` does not return after the child process
    /// has already exited, and would hang the whole test area until timeout. If the tool has not exited by the deadline it terminates it, and the failure goes into the report.
    @discardableResult
    private static func runTool(_ executable: String, _ arguments: [String], timeout: TimeInterval = 120) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        // The thread reading the pipe starts before the child process: a full pipe would keep blocking the child process.
        let reader = Task.detached { output.fileHandleForReading.readDataToEndOfFile() }
        let status: Int32 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning { process.terminate() }
            }
        }
        let collected = await reader.value
        guard status == 0 else {
            throw ConformanceError(
                message: "\(executable) \(arguments.first ?? "") exited with \(status): \(String(decoding: collected, as: UTF8.self))")
        }
        return String(decoding: collected, as: UTF8.self)
    }

    // MARK: - Node library against the real host

    @Test(.enabled("requires node on the PATH") { await PluginSDKConformanceTests.nodeExecutable() != nil })
    func nodeLibraryHandshakesKeepsTheHeartbeatAndStops() async throws {
        let command = try await Self.nodeDriverCommand()
        let sandbox = try Sandbox()
        let (host, driver) = try await start(command, pluginID: "sdk.node", sandbox: sandbox)
        defer {
            driver.stop()
            sandbox.remove()
            Task { await host.stop() }
        }

        try await driver.send(["cmd": "on", "name": "device.visible"])
        let traceMark = await host.connections.mark()
        try await driver.send(["cmd": "run"])
        let ready = await waitFor(timeout: 15) {
            await host.connections.first(after: traceMark) { $0 == .ready(pluginID: host.pluginID) } != nil
        }
        #expect(ready)
        let trace = await host.connections.elements
        let connected = trace.firstIndex(of: .connected(pluginID: host.pluginID))
        let becameReady = trace.firstIndex(of: .ready(pluginID: host.pluginID))
        #expect(connected != nil && becameReady != nil && connected! < becameReady!, "connected before ready: \(trace)")

        let controlMark = await host.controls.mark()
        try await driver.send(["cmd": "call", "path": "device.start", "args": [15]])
        let requested = await waitFor {
            await host.controls.first(after: controlMark) {
                $0 == .displayStartRequested(pluginID: host.pluginID, fps: 15)
            } != nil
        }
        #expect(requested)

        let visible = driver.mark()
        await host.server.sendDisplayNotice(.started(parameters: .current, fps: 15), to: host.pluginID)
        let shown = await waitFor { driver.event("device.visible", after: visible)?["value"] as? Bool == true }
        #expect(shown)

        // Two or more rounds of ping: the real server has a 1 s interval and 2 s timeout, and a missed answer shows up as a timeout or disconnect event.
        let settled = await host.connections.mark()
        try await Task.sleep(for: .seconds(2.5))
        let trouble = await host.connections.elements.dropFirst(settled)
        #expect(trouble.isEmpty, "heartbeat or connection trouble: \(trouble)")

        await host.server.sendShutdown(to: host.pluginID)
        let deactivated = await waitFor(timeout: 2) { driver.event("deactivated", after: visible) != nil }
        #expect(deactivated)
        let status = await driver.exited(timeout: 2)
        #expect(status == 0)
        let closed = await waitFor {
            await host.connections.first(after: traceMark) { $0 == .closed(pluginID: host.pluginID) } != nil
        }
        #expect(closed)
    }

    @Test(.enabled("requires node on the PATH") { await PluginSDKConformanceTests.nodeExecutable() != nil })
    func nodeLibraryReconnectsAfterTheHostClosesItForAViolation() async throws {
        let command = try await Self.nodeDriverCommand()
        let sandbox = try Sandbox()
        let (host, driver) = try await start(command, pluginID: "sdk.node.reconnect", sandbox: sandbox)
        defer {
            driver.stop()
            sandbox.remove()
            Task { await host.stop() }
        }

        try await driver.send(["cmd": "on", "name": "host.error"])
        let traceMark = await host.connections.mark()
        try await driver.send(["cmd": "run"])
        _ = await waitFor(timeout: 15) {
            await host.connections.first(after: traceMark) { $0 == .ready(pluginID: host.pluginID) } != nil
        }
        let rejectedMark = driver.mark()
        let reconnectMark = await host.connections.mark()
        await host.server.closeForProtocolViolation(pluginID: host.pluginID, message: "conformance test")

        let told = await waitFor { driver.event("host.error", after: rejectedMark) != nil }
        #expect(told)
        let delivered = driver.event("host.error", after: rejectedMark)?["value"] as? [String: Any]
        let code = delivered?["code"] as? String
        let message = delivered?["message"] as? String
        #expect(code == "invalidMessage" && message == "conformance test")
        let readyAgain = await waitFor(timeout: 8) {
            await host.connections.first(after: reconnectMark) { $0 == .ready(pluginID: host.pluginID) } != nil
        }
        #expect(readyAgain)
        #expect(driver.isRunning, "a protocol violation is not a reason to exit")

        await host.server.sendShutdown(to: host.pluginID)
        let status = await driver.exited(timeout: 2)
        #expect(status == 0)
    }

    // MARK: - Swift library against the real host

    @Test(.enabled(if: PluginSDKConformanceTests.swiftCompilerAvailable, "requires the Swift toolchain"))
    func swiftLibrarySendsFramesAndAudioTheRealHostTakes() async throws {
        let sandbox = try Sandbox()
        let command = try await Self.swiftDriverCommand(in: sandbox)
        let (host, driver) = try await start(command, pluginID: "sdk.swift", sandbox: sandbox)
        defer {
            driver.stop()
            sandbox.remove()
            Task { await host.stop() }
        }

        try await driver.send(["cmd": "on", "name": "device.visible"])
        let traceMark = await host.connections.mark()
        try await driver.send(["cmd": "run"])
        let ready = await waitFor(timeout: 15) {
            await host.connections.first(after: traceMark) { $0 == .ready(pluginID: host.pluginID) } != nil
        }
        #expect(ready)

        try await driver.send(["cmd": "call", "path": "device.start", "args": [30]])
        let visible = driver.mark()
        await host.server.sendDisplayNotice(.started(parameters: .current, fps: 30), to: host.pluginID)
        let shown = await waitFor { driver.event("device.visible", after: visible)?["value"] as? Bool == true }
        #expect(shown)

        // The connection server only forwards frames, and admission validation is in the on-screen display coordinator: here the same validator checks a frame, proving the host will accept it.
        let parameters = DevicePluginDisplayParameters.current
        let frameMark = await host.frames.mark()
        let speakerMark = await host.speakers.mark()
        try await driver.send(["cmd": "call", "path": "device.sendFrame", "args": [[UInt8](try Self.makeFrame()).map { Int($0) }]])
        try await driver.send(["cmd": "call", "path": "device.sendSpeaker", "args": [[1, 2, 3, 4]]])
        let frame = await waitFor {
            await host.frames.first(after: frameMark) {
                DevicePluginDisplayFrameValidator.validate(
                    jpeg: $0.jpeg, expectedWidth: parameters.width, expectedHeight: parameters.height,
                    maxBytes: parameters.maxFrameBytes) == nil
            } != nil
        }
        #expect(frame)
        let audio = await waitFor {
            await host.speakers.first(after: speakerMark) { $0.pluginID == host.pluginID && $0.pcm == Data([1, 2, 3, 4]) } != nil
        }
        #expect(audio)

        let settled = await host.connections.mark()
        try await Task.sleep(for: .seconds(2.5))
        let trouble = await host.connections.elements.dropFirst(settled)
        #expect(trouble.isEmpty, "heartbeat or connection trouble: \(trouble)")

        await host.server.sendShutdown(to: host.pluginID)
        let status = await driver.exited(timeout: 2)
        #expect(status == 0)
    }

    /// A 480×800 baseline JPEG, encoded the same way as the pixel template.
    private static func makeFrame() throws -> Data {
        guard let bitmap = CGContext(
            data: nil, width: 480, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let image = bitmap.makeImage() else {
            throw ConformanceError(message: "could not render a test frame")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            throw ConformanceError(message: "could not start a JPEG encoder")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ConformanceError(message: "could not finish a JPEG")
        }
        return data as Data
    }

    // MARK: - Real plugins under the real process host

    /// In-repo plugins (`plugins/*`) and the directories specified by `SLASHVIBE_PLUGIN_SMOKE`, going through the same chain by which the App launches plugins:
    /// manifest reading, engine resolution, configuration materialization, process hosting, connection server. Each must be ready within the time limit, run multiple heartbeat rounds without incident,
    /// and exit with 0 within 2 s after `shutdown`. When the repo has no `plugins/` directory only the externally specified targets are checked.
    /// `SLASHVIBE_PLUGIN_SMOKE` separates multiple directories with `:`; xcodebuild only forwards
    /// environment variables with the `TEST_RUNNER_` prefix, so when passing through the test script it must be written as `TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE`.
    @Test(.enabled("requires node on the PATH") { await PluginSDKConformanceTests.nodeExecutable() != nil })
    func pluginsRunUnderTheRealHost() async throws {
        var targets = try Self.pluginDirectories(under: "plugins")
        for extra in Self.extraSmokeTargets() {
        // Specified but the manifest cannot be read is a typo by the caller: record an issue, do not skip silently.
            if FileManager.default.fileExists(atPath: extra.appendingPathComponent("manifest.json").path) {
                targets.append(extra)
            } else {
                Issue.record("SLASHVIBE_PLUGIN_SMOKE: no manifest.json in the specified directory: \(extra.path)")
            }
        }
        for directory in targets {
            await Self.checkPlugin(directory, name: directory.lastPathComponent)
        }
    }

    @Test(.enabled("requires node on the PATH and the Swift toolchain") {
        await PluginSDKConformanceTests.nodeExecutable() != nil && PluginSDKConformanceTests.swiftCompilerAvailable
    })
    func templatesRunUnderTheRealHost() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }

        // No library copy in the template directory: same placement as vendor in Scripts/dev/plugin_sdk.sh.
        let node = try Self.prepareNodeTemplate(in: sandbox)
        await Self.checkPlugin(node, name: "template node-widget")
        let swift = try await Self.prepareSwiftTemplate(in: sandbox)
        await Self.checkPlugin(swift, name: "template swift-pixel", grantsDisplay: true)
    }

    private static func checkPlugin(_ directory: URL, name: String, grantsDisplay: Bool = false) async {
        let plugin: DiscoveredDevicePlugin
        switch DevicePluginManifestReader.outcome(for: directory) {
        case .loaded(let discovered): plugin = discovered
        case .failed(_, let error):
            Issue.record("\(name): the host's manifest reader rejected it: \(error)")
            return
        }
        let pluginID = plugin.manifest.id
        let sandbox: Sandbox
        do {
            sandbox = try Sandbox()
        } catch {
            Issue.record("\(name): \(error)")
            return
        }
        defer { sandbox.remove() }
        let host = Host(pluginID: pluginID)
        let resolver = makeResolver()
        do {
            let endpoint = try await host.start()
            defer { Task { await host.stop() } }
            let dataDirectory = sandbox.dataDirectory.appendingPathComponent(pluginID, isDirectory: true)
            try FileManager.default.createDirectory(
                at: dataDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let configFile = try await materializeConfig(for: plugin, in: sandbox.configDirectory)
            let command: DevicePluginLaunchCommand
            if let requirement = plugin.manifest.engine {
                switch await resolver.resolve(requirement) {
                case .failed(let issue):
                    Issue.record("\(name): the host could not resolve its engine: \(issue)")
                    return
                case .resolved(let executable):
                    command = DevicePluginLaunchCommand(
                        executableURL: URL(fileURLWithPath: executable), arguments: [plugin.manifest.entry])
                }
            } else {
                command = DevicePluginLaunchCommand(
                    executableURL: directory.appendingPathComponent(plugin.manifest.entry, isDirectory: false))
            }
            let exitMark = await host.exits.mark()
            let traceMark = await host.connections.mark()
            let controlMark = await host.controls.mark()
            _ = try await host.launch(
                plugin: plugin, command: command,
                environment: Host.environment(
                    endpoint: endpoint,
                    configFile: configFile,
                    dataDirectory: dataDirectory.path,
                    path: await resolver.pathEnvironment()))

            let ready = await waitFor(timeout: 20) {
                await host.connections.first(after: traceMark) { $0 == .ready(pluginID: pluginID) } != nil
            }
            await report(ready, "\(name): not ready within 20 s", host: host, pluginID: pluginID)
            guard ready else {
                await host.kill(pluginID)
                return
            }
            if grantsDisplay {
                await checkFrames(name: name, host: host, pluginID: pluginID, controlMark: controlMark)
            }

            let settled = await host.connections.mark()
            try await Task.sleep(for: .seconds(2.5))
            let trouble = await host.connections.elements.dropFirst(settled)
            await report(trouble.isEmpty, "\(name): heartbeat or connection trouble while idle: \(trouble)", host: host, pluginID: pluginID)

            await host.server.sendShutdown(to: pluginID)
            let exit = await waitFor(timeout: 2) { await host.exits.first(after: exitMark) { $0.pluginID == pluginID } != nil }
            let status = await host.exits.first(after: exitMark) { $0.pluginID == pluginID }?.terminationStatus
            await report(
                exit && status == 0,
                "\(name): did not exit with status 0 within 2 s of shutdown (status: \(String(describing: status)))",
                host: host, pluginID: pluginID)
            await host.kill(pluginID)
        } catch {
            Issue.record("\(name): \(error)")
        }
    }

    /// Grants a display session and confirms the incoming frames pass the host's admission validation.
    private static func checkFrames(name: String, host: Host, pluginID: String, controlMark: Int) async {
        let requested = await waitFor {
            await host.controls.first(after: controlMark) {
                $0 == .displayStartRequested(pluginID: pluginID, fps: 30)
            } != nil
        }
        await report(requested, "\(name): did not ask for the screen at 30 fps", host: host, pluginID: pluginID)
        guard requested else { return }

        let parameters = DevicePluginDisplayParameters.current
        let frameMark = await host.frames.mark()
        await host.server.sendDisplayNotice(.started(parameters: parameters, fps: 30), to: pluginID)
        let arrived = await waitFor { await host.frames.first(after: frameMark) { $0.pluginID == pluginID } != nil }
        guard arrived, let frame = await host.frames.first(after: frameMark, where: { $0.pluginID == pluginID }) else {
            await report(false, "\(name): sent no frame after the session started", host: host, pluginID: pluginID)
            return
        }
        let rejection = DevicePluginDisplayFrameValidator.validate(
            jpeg: frame.jpeg, expectedWidth: parameters.width, expectedHeight: parameters.height,
            maxBytes: parameters.maxFrameBytes)
        await report(
            rejection == nil, "\(name): the host would reject its frame: \(String(describing: rejection))",
            host: host, pluginID: pluginID)
    }

    /// On failure, the plugin's own output tail is recorded into the issue together: the host only puts stdout / stderr on the App's Output page.
    private static func report(_ ok: Bool, _ problem: String, host: Host, pluginID: String) async {
        guard !ok else { return }
        let tail = await host.output.elements.filter { $0.pluginID == pluginID }.flatMap(\.lines).suffix(20)
        let details = tail.isEmpty ? "" : "\n\(tail.joined(separator: "\n"))"
        Issue.record("\(problem)\(details)")
    }

    /// Configuration file written before the App's first launch: each declared item takes its default (the result of `DevicePluginAssetCoordinator.effectiveValues` when there is no stored value).
    private static func materializeConfig(for plugin: DiscoveredDevicePlugin, in directory: URL) async throws -> String {
        let store = DevicePluginConfigStore(configDirectory: directory)
        var values: [String: DevicePluginConfigValue] = [:]
        for field in plugin.manifest.config {
            values[field.key] = field.resolvedDefaultValue
        }
        try await store.save(pluginID: plugin.manifest.id, values: values)
        return store.fileURL(pluginID: plugin.manifest.id).path
    }

    private static func pluginDirectories(under folder: String) throws -> [URL] {
        let root = repoRoot.appendingPathComponent(folder, isDirectory: true)
        // When the repo does not have this directory there is no in-repo target: return empty, and the real process chain is covered by the template cases.
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func extraSmokeTargets() -> [URL] {
        (ProcessInfo.processInfo.environment["SLASHVIBE_PLUGIN_SMOKE"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0), isDirectory: true) }
    }

    private static func prepareNodeTemplate(in sandbox: Sandbox) throws -> URL {
        let copy = sandbox.root.appendingPathComponent("node-widget", isDirectory: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("sdk/templates/node-widget"), to: copy)
        let library = copy.appendingPathComponent("node_modules/slashvibe", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("sdk/node/dist"), to: library.appendingPathComponent("dist"))
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("sdk/node/package.json"), to: library.appendingPathComponent("package.json"))
        return copy
    }

    private static func prepareSwiftTemplate(in sandbox: Sandbox) async throws -> URL {
        let copy = sandbox.root.appendingPathComponent("swift-pixel", isDirectory: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("sdk/templates/swift-pixel"), to: copy)
        let library = repoRoot.appendingPathComponent("sdk/swift/PluginLinkClient.swift")
        try FileManager.default.copyItem(at: library, to: copy.appendingPathComponent("PluginLinkClient.swift"))
        try await runTool("/usr/bin/xcrun", [
            "swiftc", "-O", library.path, copy.appendingPathComponent("main.swift").path,
            "-o", copy.appendingPathComponent("pixels").path,
        ])
        return copy
    }
}
