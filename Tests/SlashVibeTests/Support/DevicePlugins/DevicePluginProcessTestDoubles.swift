import Foundation
import SlashVibeApplication
import SlashVibeDomain

/// Process hosting test stub: does not really spawn processes, pids increment one by one, exits are reported explicitly by the test. `launch` can be
/// gated (closeLaunchGate) to hold spawn in the "in flight" state, to observe the behavior of stop and backoff
/// midway through a launch.
actor StubProcessHost: DevicePluginProcessHostPort {
    private(set) var launched: [DiscoveredDevicePlugin] = []
    private(set) var launchCommands: [DevicePluginLaunchCommand] = []
    private(set) var environments: [[String: String]] = []
    private(set) var launchedPIDs: [Int32] = []
    /// Number of times launch was called (including the one that has not returned and is being gated).
    private(set) var launchAttempts = 0
    /// pid of the launch that is being gated and has not yet returned.
    private(set) var inFlightPID: Int32?
    private(set) var terminatedPluginIDs: [String] = []
    private(set) var forceTerminatedPluginIDs: [String] = []
    /// Processes that have been sent a stop signal (SIGTERM/SIGKILL) but have not yet reported exit.
    private(set) var terminatedAwaitingExit: Set<Int32> = []

    private var currentPIDByPlugin: [String: Int32] = [:]
    private var lastLaunchedPluginID: String?
    private var nextPID: Int32 = 4242
    private var launchError: DevicePluginProcessError?
    private var gateClosed = false
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []

    let exitEvents: AsyncStream<DevicePluginExitEvent>
    let exitContinuation: AsyncStream<DevicePluginExitEvent>.Continuation
    let outputEvents: AsyncStream<DevicePluginOutputEvent>
    private let outputContinuation: AsyncStream<DevicePluginOutputEvent>.Continuation

    init() {
        (exitEvents, exitContinuation) = AsyncStream.makeStream(of: DevicePluginExitEvent.self)
        (outputEvents, outputContinuation) = AsyncStream.makeStream(of: DevicePluginOutputEvent.self)
    }

    // MARK: - Setup

    func setLaunchError(_ error: DevicePluginProcessError?) {
        launchError = error
    }

    /// Closes the gate: from then on every launch hangs until openLaunchGate.
    func closeLaunchGate() {
        gateClosed = true
    }

    func openLaunchGate() {
        gateClosed = false
        let waiters = gateWaiters
        gateWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    // MARK: - Ports

    func launch(
        plugin: DiscoveredDevicePlugin,
        command: DevicePluginLaunchCommand,
        environment: [String: String]
    ) async throws(DevicePluginProcessError) -> Int32 {
        launchAttempts += 1
        let pid = nextPID
        nextPID += 1
        inFlightPID = pid
        defer { inFlightPID = nil }
        if gateClosed {
            await withCheckedContinuation { gateWaiters.append($0) }
        }
        if let launchError {
            throw launchError
        }
        launched.append(plugin)
        launchCommands.append(command)
        environments.append(environment)
        launchedPIDs.append(pid)
        currentPIDByPlugin[plugin.manifest.id] = pid
        lastLaunchedPluginID = plugin.manifest.id
        return pid
    }

    func terminate(pluginID: String) {
        terminatedPluginIDs.append(pluginID)
        if let pid = currentPIDByPlugin[pluginID] {
            terminatedAwaitingExit.insert(pid)
        }
    }

    func forceTerminate(pluginID: String) {
        forceTerminatedPluginIDs.append(pluginID)
        if let pid = currentPIDByPlugin[pluginID] {
            terminatedAwaitingExit.insert(pid)
        }
    }

    // MARK: - Events

    func simulateExit(_ event: DevicePluginExitEvent) {
        terminatedAwaitingExit.remove(event.pid)
        exitContinuation.yield(event)
    }

    /// Makes the plugin's current process report exit; status is non-zero by default, i.e. a crash.
    func simulateExit(pluginID: String, status: Int32 = 1) {
        guard let pid = currentPIDByPlugin[pluginID] else { return }
        simulateExit(DevicePluginExitEvent(pluginID: pluginID, pid: pid, terminationStatus: status))
    }

    /// Makes the most recently launched process report exit; status is non-zero by default, i.e. a crash.
    func simulateExitOfLastLaunch(status: Int32 = 1) {
        guard let pid = launchedPIDs.last, let pluginID = lastLaunchedPluginID else { return }
        simulateExit(
            DevicePluginExitEvent(pluginID: pluginID, pid: pid, terminationStatus: status))
    }

    func simulateOutput(_ event: DevicePluginOutputEvent) {
        outputContinuation.yield(event)
    }

    /// Rehearses "the process exits before launch returns": reports exit with the pid that launch will get,
    /// and after the gate opens launch returns the same pid.
    func simulateExitBeforeLaunchReturns(pluginID: String, status: Int32 = 1) {
        guard let pid = inFlightPID else { return }
        exitContinuation.yield(
            DevicePluginExitEvent(pluginID: pluginID, pid: pid, terminationStatus: status))
    }

    func launchCount() -> Int {
        launched.count
    }
}

actor StubEngineResolver: DevicePluginEngineResolverPort {
    private var resolution: DevicePluginEngineResolution = .resolved(executablePath: "/usr/bin/true")
    private(set) var resolvedRequirements: [DevicePluginEngineRequirement] = []
    private var searchPath = "/usr/bin:/bin"

    func setResolution(_ resolution: DevicePluginEngineResolution) {
        self.resolution = resolution
    }

    func setSearchPath(_ path: String) {
        searchPath = path
    }

    func resolve(_ requirement: DevicePluginEngineRequirement) async -> DevicePluginEngineResolution {
        resolvedRequirements.append(requirement)
        return resolution
    }

    func pathEnvironment() async -> String {
        searchPath
    }
}
