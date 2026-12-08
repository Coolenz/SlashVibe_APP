import Foundation
import os
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing

// MARK: - Test setup

/// Synchronous-read stand-in for the enablement source of truth: plays the isEnabled of assets and configuration, and tests rewrite it directly.
final class EnablementTruth: @unchecked Sendable {
    private let disabled = OSAllocatedUnfairLock(initialState: Set<String>())

    func set(_ pluginID: String, enabled: Bool) {
        disabled.withLock {
            if enabled {
                $0.remove(pluginID)
            } else {
                $0.insert(pluginID)
            }
        }
    }

    func isEnabled(_ pluginID: String) -> Bool {
        disabled.withLock { !$0.contains(pluginID) }
    }
}

/// Model that fetches launch inputs on demand: orchestration fetches the plugin and access point on each launch, and returns the new version after replacement;
/// withhold simulates access-point issuance failure (the connection server did not start).
actor LaunchInputStore {
    private var plugin: DiscoveredDevicePlugin
    private var withheld = false
    private(set) var requests: [String] = []

    init(plugin: DiscoveredDevicePlugin) {
        self.plugin = plugin
    }

    func replace(_ plugin: DiscoveredDevicePlugin) {
        self.plugin = plugin
    }

    func withhold() {
        withheld = true
    }

    func inputs(_ pluginID: String) -> DevicePluginProcessCoordinator.LaunchInputs? {
        requests.append(pluginID)
        guard !withheld, plugin.manifest.id == pluginID else { return nil }
        return DevicePluginProcessCoordinator.LaunchInputs(
            plugin: plugin,
            accessPoint: PluginLinkAccessPoint(
                webSocketURL: "ws://127.0.0.1:54321/",
                token: "token-\(pluginID)",
                configFileURL: "/tmp/sv-process-tests/\(pluginID).json"))
    }
}

/// A nap that can be released: when not released, backoff and stop timers stay in place, so tests can observe intermediate phases.
/// Release picks waiters by duration -- within one stop, the grace timer and the stop timer are both waiting and must expire separately.
actor GatedNap {
    private var waiters: [(seconds: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
    private var permits: [TimeInterval] = []

    func nap(_ seconds: TimeInterval) async {
        if let index = permits.firstIndex(of: seconds) {
            permits.remove(at: index)
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append((seconds, continuation))
        }
    }

    /// Releases one nap of the given duration; when there is no waiter it is recorded as a permit.
    func release(of seconds: TimeInterval) {
        if let index = waiters.firstIndex(where: { $0.seconds == seconds }) {
            waiters.remove(at: index).continuation.resume()
        } else {
            permits.append(seconds)
        }
    }

    /// Releases all waiting naps (used when the grace and stop timers expire together).
    func releaseAll() {
        let pending = waiters
        waiters = []
        for waiter in pending {
            waiter.continuation.resume()
        }
    }
}

/// Record of stop requests, playing the connection server: a plugin with an active connection returns delivered.
actor ShutdownRecorder {
    private(set) var requests: [String] = []
    private var liveConnections: Set<String> = []

    func setConnected(_ pluginID: String) {
        liveConnections.insert(pluginID)
    }

    func request(_ pluginID: String) -> Bool {
        requests.append(pluginID)
        return liveConnections.contains(pluginID)
    }
}

actor Signal {
    private(set) var isSet = false

    func set() {
        isSet = true
    }
}

actor ProcessStateCollector {
    private(set) var states: [[String: DevicePluginProcessState]] = []

    func collect(_ stream: AsyncStream<[String: DevicePluginProcessState]>) {
        Task {
            for await state in stream {
                await self.append(state)
            }
        }
    }

    private func append(_ state: [String: DevicePluginProcessState]) {
        states.append(state)
    }

    func latest(_ pluginID: String) -> DevicePluginProcessState? {
        states.last?[pluginID]
    }

    func latestPhase(_ pluginID: String) -> DevicePluginProcessPhase? {
        states.last?[pluginID]?.phase
    }
}

struct ProcessEnvironment {
    let coordinator: DevicePluginProcessCoordinator
    let processHost: StubProcessHost
    let engineResolver: StubEngineResolver
    let inputs: LaunchInputStore
    let shutdowns: ShutdownRecorder
    let states: ProcessStateCollector
    let enablement: EnablementTruth
}

private func waitUntil(
    timeout: TimeInterval = 5,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @escaping @Sendable () async -> Bool
) async throws {
    await eventuallyHolds(timeout: .seconds(timeout), sourceLocation: sourceLocation, condition)
}

// MARK: - Suite

// One group of cases per row of the transition table (plugin-process-lifecycle"Transition table", "Verification"). The stub process
// does not handshake, the alive phase is waitingForConnection; connection state is advanced explicitly with noteConnected /
// noteReady.
@Suite
struct DevicePluginProcessCoordinatorTests {
    private func makePlugin(
        id: String,
        version: String = "1.0.0",
        engine: DevicePluginEngineRequirement? = nil
    ) throws -> DiscoveredDevicePlugin {
        DiscoveredDevicePlugin(
            manifest: try DevicePluginManifest(
                id: id,
                displayName: id,
                entry: "run.sh",
                version: version,
                engine: engine),
            directory: URL(fileURLWithPath: "/tmp/sv-process-tests/\(id)"))
    }

    private func makeEnvironment(
        plugin: DiscoveredDevicePlugin,
        configuration: DevicePluginProcessCoordinator.Configuration = .init(),
        nap: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in }
    ) async -> ProcessEnvironment {
        let processHost = StubProcessHost()
        let engineResolver = StubEngineResolver()
        let inputs = LaunchInputStore(plugin: plugin)
        let shutdowns = ShutdownRecorder()
        let enablement = EnablementTruth()
        let coordinator = DevicePluginProcessCoordinator(
            processHost: processHost,
            engineResolver: engineResolver,
            launchInputs: { pluginID in await inputs.inputs(pluginID) },
            isEnabled: { enablement.isEnabled($0) },
            requestShutdown: { pluginID in await shutdowns.request(pluginID) },
            configuration: configuration,
            nap: nap)
        await coordinator.activate()
        let states = ProcessStateCollector()
        await states.collect(await coordinator.makeStateStream())
        return ProcessEnvironment(
            coordinator: coordinator,
            processHost: processHost,
            engineResolver: engineResolver,
            inputs: inputs,
            shutdowns: shutdowns,
            states: states,
            enablement: enablement)
    }

    /// Before claiming, write the enablement state to the given value -- the source of truth comes before the claim, and the claim decides by it whether to launch.
    private func adopt(
        _ environment: ProcessEnvironment,
        _ pluginID: String,
        enabled: Bool = true
    ) async {
        environment.enablement.set(pluginID, enabled: enabled)
        await environment.coordinator.adopt(pluginID)
    }

    /// Enable or disable: the source of truth changes first (orchestration writes to disk first), and process management then converges by it.
    private func setEnabled(
        _ environment: ProcessEnvironment,
        _ pluginID: String,
        _ enabled: Bool
    ) async {
        environment.enablement.set(pluginID, enabled: enabled)
        await environment.coordinator.reconcile(pluginID)
    }

    /// Claim as enabled, and wait until the process is alive.
    private func launchEnabled(
        _ environment: ProcessEnvironment,
        _ pluginID: String
    ) async throws {
        await adopt(environment, pluginID)
        try await waitUntil { await environment.states.latestPhase(pluginID) == .waitingForConnection }
    }

    // MARK: Claim and enable

    @Test
    func adoptEnabledLaunchesWithInjectedAccessPoint() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))

        await adopt(environment, "a.alpha")

        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
        let injected = await environment.processHost.environments.first ?? [:]
        #expect(injected[PluginLinkAccessPoint.tokenEnvironmentKey] == "token-a.alpha")
        #expect(injected[PluginLinkAccessPoint.webSocketURLEnvironmentKey] == "ws://127.0.0.1:54321/")
        // BYOR: the harvested login PATH is injected into the plugin subprocess.
        #expect(injected["PATH"] == "/usr/bin:/bin")
    }

    @Test
    func enableLaunchesADisabledPluginAndIsIdempotentWhileAlive() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        await adopt(environment, "a.alpha", enabled: false)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
        // Repeated claims are idempotent: an already claimed plugin is not re-claimed on enablement state changes, and changing it only goes through reconcile.
        environment.enablement.set("a.alpha", enabled: true)
        await environment.coordinator.adopt("a.alpha")
        #expect(await environment.processHost.launchCount() == 0)

        await environment.coordinator.reconcile("a.alpha")
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }

        // Already enabled is idempotent: if the process is alive, nothing is done.
        await environment.coordinator.reconcile("a.alpha")
        // wait-exempt: a quiet period: no second launch or termination arrives for 50 ms.
        for _ in 0..<50 {
            let launched = await environment.processHost.launchCount()
            let terminated = await environment.processHost.terminatedPluginIDs
            if launched != 1 || !terminated.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
    }

    /// There is only one copy of the enablement state: after disabling is written to disk, even if nobody calls reconcile, the next publish reports disabled by the new source of truth.
    @Test
    func publishedPhaseFollowsTheEnablementTruthWithoutReconcile() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        environment.enablement.set("a.alpha", enabled: false)
        // Another event triggers a full publish.
        await environment.coordinator.noteDisconnected("a.alpha")

        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
    }

    @Test
    func startWithoutLaunchInputsLandsLaunchFailed() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        // The connection server did not start: access point issuance fails, handled as a launch failure.
        await environment.inputs.withhold()

        await adopt(environment, "a.alpha")

        try await waitUntil { await environment.states.latestPhase("a.alpha") == .launchFailed }
        #expect(await environment.processHost.launchAttempts == 0)
        #expect(await environment.states.latest("a.alpha")?.failure == .serviceUnavailable)
    }

    /// Enable immediately after disabling, with the old process exiting late: wait for it to exit before launching, and do not coexist with it.
    @Test
    func enableDuringDisableRelaunchesOnlyAfterTheLateExit() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        await setEnabled(environment, "a.alpha", false)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
        await setEnabled(environment, "a.alpha", true)

        // Stop already requested: launch only after the old process exits, without jumping ahead; the UI shows starting first.
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .launching }
        #expect(await environment.processHost.launchCount() == 1)

        await environment.processHost.simulateExitOfLastLaunch(status: 15)
        try await waitUntil { await environment.processHost.launchCount() == 2 }
        await environment.coordinator.noteConnected("a.alpha")
        await environment.coordinator.noteReady("a.alpha")
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .running }
    }

    // MARK: Disable

    @Test
    func disableRequestsShutdownFirstThenEscalatesToSigterm() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await environment.shutdowns.setConnected("a.alpha")
        await environment.coordinator.noteConnected("a.alpha")

        await setEnabled(environment, "a.alpha", false)

        // The connection is alive: give the plugin a chance to exit by itself first, no signal; the UI immediately shows disabled.
        try await waitUntil { await environment.shutdowns.requests == ["a.alpha"] }
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }

        // The grace period expires and it still has not exited: escalate to SIGTERM.
        await nap.release(of: 2)
        try await waitUntil { await environment.processHost.terminatedPluginIDs == ["a.alpha"] }
        #expect(await environment.processHost.forceTerminatedPluginIDs.isEmpty)

        await environment.processHost.simulateExitOfLastLaunch(status: 0)
        await eventuallyHolds { await environment.coordinator.currentPids().isEmpty }
        // wait-exempt: a quiet period: no restart triggers after stop exit for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        // A stop does not trigger any restart path.
        #expect(await environment.processHost.launchCount() == 1)
        #expect(await environment.states.latestPhase("a.alpha") == .disabled)
    }

    @Test
    func disableWithoutConnectionSendsSigtermAtOnce() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        await setEnabled(environment, "a.alpha", false)

        // The connection was not there when the stop began: SIGTERM directly.
        #expect(await environment.processHost.terminatedPluginIDs == ["a.alpha"])
        #expect(await environment.shutdowns.requests.isEmpty)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }

        await environment.processHost.simulateExitOfLastLaunch(status: 15)
        await eventuallyHolds { await environment.coordinator.currentPids().isEmpty }
        // wait-exempt: a quiet period: no relaunch triggers after stop exit for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
    }

    @Test
    func disableDuringLaunchStopsTheProcessOnBirth() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        await environment.processHost.closeLaunchGate()
        let adoptTask = Task { await adopt(environment, "a.alpha") }
        try await waitUntil { await environment.processHost.launchAttempts == 1 }

        await setEnabled(environment, "a.alpha", false)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
        // The process has not been born yet: send no signal for now, and send SIGTERM right after it is born.
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)

        await environment.processHost.openLaunchGate()
        try await waitUntil { await environment.processHost.terminatedPluginIDs == ["a.alpha"] }
        await environment.processHost.simulateExitOfLastLaunch(status: 15)
        await adoptTask.value
        await eventuallyHolds { await environment.coordinator.currentPids().isEmpty }
        // wait-exempt: a quiet period: no relaunch triggers after stop-on-birth exit for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
    }

    @Test
    func disableDuringBackoffCancelsTheQueuedLaunch() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }

        // Disable during backoff: invalidate the queued launch, with no process and nothing to wait for.
        await setEnabled(environment, "a.alpha", false)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
        let publishesBefore = await environment.states.states.count
        await nap.release(of: 0.5)
        await eventuallyHolds { await environment.states.states.count > publishesBefore }
        // wait-exempt: a quiet period: no queued launch fires after backoff release for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
        #expect(await environment.states.latestPhase("a.alpha") == .disabled)
    }

    @Test
    func stopTimeoutEscalatesToSigkill() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await setEnabled(environment, "a.alpha", false)
        try await waitUntil { await environment.processHost.terminatedPluginIDs == ["a.alpha"] }
        #expect(await environment.processHost.forceTerminatedPluginIDs.isEmpty)

        // The stop timeout expires: escalate to SIGKILL, and afterwards completion is still defined by the exit event.
        await nap.release(of: 5)
        try await waitUntil { await environment.processHost.forceTerminatedPluginIDs == ["a.alpha"] }
        await environment.processHost.simulateExitOfLastLaunch(status: 9)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
    }

    // MARK: Restart

    @Test
    func restartStopsOverTheWireThenRelaunchesWithoutBackoffPenalty() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await environment.shutdowns.setConnected("a.alpha")
        await environment.coordinator.noteConnected("a.alpha")

        await environment.coordinator.restart("a.alpha")

        try await waitUntil { await environment.shutdowns.requests == ["a.alpha"] }
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .launching }

        // A well-behaved plugin receives shutdown and exits by itself: launch immediately after exit.
        await environment.processHost.simulateExitOfLastLaunch(status: 0)
        try await waitUntil { await environment.processHost.launchCount() == 2 }
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }

        // A manual restart does not advance the retry count: a real crash afterwards still takes the first step of the ladder, 0.5.
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
    }

    // MARK: Launch failure and engine not ready

    @Test
    func launchFailureKeepsThePluginEnabledUntilRestarted() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        await environment.processHost.setLaunchError(.entryNotFound("/tmp/sv-process-tests/missing.sh"))

        await adopt(environment, "a.alpha")

        try await waitUntil { await environment.states.latestPhase("a.alpha") == .launchFailed }
        // wait-exempt: a quiet period: no automatic retry launches for 100 ms.
        for _ in 0..<100 {
            if await environment.processHost.launchAttempts != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        // A persistent failure is not retried automatically: only when the user clicks restart does it start over, and the enablement state does not change.
        #expect(await environment.processHost.launchAttempts == 1)

        await environment.processHost.setLaunchError(nil)
        await environment.coordinator.restart("a.alpha")
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
        #expect(await environment.processHost.launchCount() == 1)
    }

    @Test
    func engineNotReadyLandsLaunchFailedWithIssue() async throws {
        let requirement = DevicePluginEngineRequirement(kind: .node, minimumVersion: "22")
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.script", engine: requirement))
        await environment.engineResolver.setResolution(.failed(.notFound(requirement: requirement)))

        await adopt(environment, "a.script")

        try await waitUntil { await environment.states.latestPhase("a.script") == .launchFailed }
        #expect(await environment.states.latest("a.script")?.engineIssue == .notFound(requirement: requirement))
        #expect(await environment.processHost.launchAttempts == 0)
    }

    // MARK: Connection state and phase

    @Test
    func phasesFollowConnectionReadiness() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        await environment.coordinator.noteConnected("a.alpha")
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .initializing }
        await environment.coordinator.noteReady("a.alpha")
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .running }
        await environment.coordinator.noteDisconnected("a.alpha")
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
    }

    // MARK: Process exit and heartbeat

    @Test
    func crashSchedulesBackoffRelaunch() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")

        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
        #expect(await environment.states.latest("a.alpha")?.restartAttempt == 1)
        #expect(await environment.processHost.launchCount() == 1)

        await nap.release(of: 0.5)
        try await waitUntil { await environment.processHost.launchCount() == 2 }
        // Every launch takes launch inputs and the access point afresh, and the injected environment is replaced.
        #expect(await environment.processHost.environments.count == 2)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
    }

    @Test
    func onlyReadyResetsTheBackoffLadder() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")

        // First crash: the first step of the ladder, 0.5.
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
        await nap.release(of: 0.5)
        try await waitUntil { await environment.processHost.launchCount() == 2 }
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }

        // A successful handshake does not count as stable: the retry count is not reset, and the next crash takes the second step of the ladder.
        await environment.coordinator.noteConnected("a.alpha")
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 1)
        }
        await nap.release(of: 1)
        try await waitUntil { await environment.processHost.launchCount() == 3 }
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }

        // Ready resets the retry count to zero: crashing again still restarts from the first step of the ladder.
        await environment.coordinator.noteConnected("a.alpha")
        await environment.coordinator.noteReady("a.alpha")
        try await waitUntil { await environment.states.latest("a.alpha")?.restartAttempt == 0 }
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
    }

    @Test
    func heartbeatTimeoutKillsTheProcessAndRestartsAfterBackoff() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await environment.coordinator.noteConnected("a.alpha")
        await environment.coordinator.noteReady("a.alpha")

        await environment.coordinator.noteHeartbeatTimedOut("a.alpha")

        // Hang: SIGKILL directly, no shutdown; the connection state returns to disconnected at the same time.
        try await waitUntil { await environment.processHost.forceTerminatedPluginIDs == ["a.alpha"] }
        #expect(await environment.shutdowns.requests.isEmpty)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }

        // After the exit event arrives it is treated as dying by itself: restart after backoff.
        await environment.processHost.simulateExitOfLastLaunch(status: 9)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
        await nap.release(of: 0.5)
        try await waitUntil { await environment.processHost.launchCount() == 2 }
    }

    @Test
    func staleExitForAnotherPidIsIgnored() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        let publishesBefore = await environment.states.states.count
        await environment.processHost.simulateExit(
            DevicePluginExitEvent(pluginID: "a.alpha", pid: 999_999, terminationStatus: 1))
        await eventuallyHolds { await environment.states.states.count > publishesBefore }
        // wait-exempt: a quiet period: stale exit triggers no phase change or relaunch for 50 ms.
        for _ in 0..<50 {
            let phase = await environment.states.latestPhase("a.alpha")
            let count = await environment.processHost.launchCount()
            if phase != .waitingForConnection || count != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(await environment.states.latestPhase("a.alpha") == .waitingForConnection)
        #expect(await environment.processHost.launchCount() == 1)
    }

    @Test
    func exitBeforeLaunchReturnsIsReconciledByPid() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        await environment.processHost.closeLaunchGate()
        let adoptTask = Task { await adopt(environment, "a.alpha") }
        try await waitUntil { await environment.processHost.launchAttempts == 1 }

        // The process exits before launch returns: the exit event arrives first, and after reconciling by pid it goes through crash backoff.
        await environment.processHost.simulateExitBeforeLaunchReturns(pluginID: "a.alpha", status: 1)
        await environment.processHost.openLaunchGate()
        await adoptTask.value

        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
        await nap.release(of: 0.5)
        try await waitUntil { await environment.processHost.launchCount() == 1 }
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
    }

    // MARK: Removal and replacement

    /// Same-id replacement while running before the replacement: the new version is launched only after the old process exits, two launches in total.
    @Test
    func replacementHoldsTheRelaunchUntilTheOrchestratorReleasesIt() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha", version: "1.0.0"))
        try await launchEnabled(environment, "a.alpha")

        let halted = Signal()
        let haltTask = Task {
            await environment.coordinator.halt("a.alpha")
            await halted.set()
        }
        try await waitUntil { await environment.processHost.terminatedPluginIDs == ["a.alpha"] }
        #expect(await halted.isSet == false)

        await environment.processHost.simulateExitOfLastLaunch(status: 15)
        await haltTask.value
        // No automatic launch after exit: the enablement state has not changed, and it is released once orchestration has swapped the directory.
        // wait-exempt: a quiet period: no automatic launch happens while relaunch is held for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)

        await environment.inputs.replace(try makePlugin(id: "a.alpha", version: "2.0.0"))
        await environment.coordinator.reconcile("a.alpha")
        try await waitUntil { await environment.processHost.launchCount() == 2 }
        #expect(await environment.processHost.launched.last?.manifest.version == "2.0.0")
    }

    /// Disabled midway through startup and launch failed, then after enabling the process crashes: the phase enters restarting, and it is launched again.
    @Test
    func disableDuringLaunchThenLaunchFailureThenEnableThenCrashEntersRestarting() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        await environment.processHost.closeLaunchGate()
        let adoptTask = Task { await adopt(environment, "a.alpha") }
        try await waitUntil { await environment.processHost.launchAttempts == 1 }

        await setEnabled(environment, "a.alpha", false)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .disabled }
        await environment.processHost.setLaunchError(.entryNotFound("/tmp/sv-process-tests/missing.sh"))
        let publishesBefore = await environment.states.states.count
        await environment.processHost.openLaunchGate()
        await adoptTask.value
        await eventuallyHolds { await environment.states.states.count > publishesBefore }
        #expect(await environment.states.latestPhase("a.alpha") == .disabled)

        await environment.processHost.setLaunchError(nil)
        await setEnabled(environment, "a.alpha", true)
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }

        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try await waitUntil {
            await environment.states.latestPhase("a.alpha") == .restarting(nextDelaySeconds: 0.5)
        }
        await nap.release(of: 0.5)
        try await waitUntil { await environment.processHost.launchCount() == 2 }
    }

    @Test
    func haltWaitsForTheExitAndForgetClearsTheRecord() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        let halted = Signal()
        let haltTask = Task {
            await environment.coordinator.halt("a.alpha")
            await halted.set()
        }
        try await waitUntil { await environment.processHost.terminatedPluginIDs == ["a.alpha"] }
        #expect(await halted.isSet == false)
        await environment.processHost.simulateExitOfLastLaunch(status: 15)
        await haltTask.value
        #expect(await halted.isSet)

        await environment.coordinator.forget("a.alpha")
        try await waitUntil { await environment.states.latest("a.alpha") == nil }
        await environment.coordinator.reconcile("a.alpha")
        // wait-exempt: a quiet period: forgotten plugin does not launch on reconcile for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
    }

    // MARK: Host exit

    @Test
    func stopAllStopsEverythingOverTheSameLadder() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await environment.shutdowns.setConnected("a.alpha")
        await environment.coordinator.noteConnected("a.alpha")

        let stopAllTask = Task { await environment.coordinator.stopAll() }
        try await waitUntil { await environment.shutdowns.requests == ["a.alpha"] }
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)

        // On grace expiry escalate to SIGTERM, on stop timeout expiry escalate to SIGKILL; host exit returns within this time limit.
        await nap.releaseAll()
        try await waitUntil { await environment.processHost.forceTerminatedPluginIDs == ["a.alpha"] }
        await environment.processHost.simulateExitOfLastLaunch(status: 9)
        await stopAllTask.value
        await eventuallyHolds { await environment.coordinator.currentPids().isEmpty }
        // No revival after exit.
        // wait-exempt: a quiet period: no revival launch occurs after stopAll exit for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
    }
}

// MARK: Stop, restart and ready time limits

extension DevicePluginProcessCoordinatorTests {
    @Test
    func crashesInARowUpToTheLimitStopRestartingUntilUserRestarts() async throws {
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            configuration: .init(crashLimit: 3))
        try await launchEnabled(environment, "a.alpha")

        for launches in 1...3 {
            try await waitUntil { await environment.processHost.launchCount() == launches }
            try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
            await environment.processHost.simulateExitOfLastLaunch()
        }

        try await waitUntil { await environment.states.latestPhase("a.alpha") == .launchFailed }
        #expect(await environment.states.latest("a.alpha")?.failure == .crashLoop(crashes: 3))
        // wait-exempt: a quiet period: no further restart fires after crash limit for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 3 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 3)

        await environment.coordinator.restart("a.alpha")
        // Wait for the state stream, not for the launch: the stream's reader takes a frame in its own turn, so right after the
        // launch it may still hold the "launch failed" frame.
        try await waitUntil { await environment.states.latestPhase("a.alpha") == .waitingForConnection }
        #expect(await environment.processHost.launchCount() == 4)
        #expect(await environment.states.latest("a.alpha")?.failure == nil)
    }

    @Test
    func notReadyInTimeStopsTheProcessWithoutRelaunching() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            configuration: .init(readyTimeoutSeconds: 7),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")

        await nap.release(of: 7)
        try await waitUntil { await environment.processHost.terminatedPluginIDs == ["a.alpha"] }
        await environment.processHost.simulateExitOfLastLaunch(status: 15)

        try await waitUntil { await environment.states.latestPhase("a.alpha") == .launchFailed }
        #expect(await environment.states.latest("a.alpha")?.failure == .notReady(timeoutSeconds: 7))
        await eventuallyHolds { await environment.coordinator.currentPids().isEmpty }
        // wait-exempt: a quiet period: no relaunch fires after readiness-timeout exit for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
    }

    @Test
    func readyBeforeTheTimeLimitKeepsRunning() async throws {
        let nap = GatedNap()
        let environment = await makeEnvironment(
            plugin: try makePlugin(id: "a.alpha"),
            configuration: .init(readyTimeoutSeconds: 7),
            nap: { await nap.nap($0) })
        try await launchEnabled(environment, "a.alpha")
        await environment.coordinator.noteConnected("a.alpha")
        await environment.coordinator.noteReady("a.alpha")
        try #require(await eventuallyHolds { await environment.states.latestPhase("a.alpha") == .running })

        let publishesBefore = await environment.states.states.count
        await nap.release(of: 7)
        await eventuallyHolds { await environment.states.states.count > publishesBefore }
        // wait-exempt: a quiet period: late ready timer triggers no termination for 50 ms.
        for _ in 0..<50 {
            let phase = await environment.states.latestPhase("a.alpha")
            let terminated = await environment.processHost.terminatedPluginIDs
            if phase != .running || !terminated.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.states.latestPhase("a.alpha") == .running)
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
    }

    // MARK: pid exposure

    /// Source of truth of the pid for the management page's resource sampling (docs/modules/Plugins/overview.md"Plugin management page"):
    /// live processes are in the table; the exit event removes the old generation's pid, and the restarted new generation takes its place.
    @Test
    func currentPidsTrackTheLivingProcessThroughARestart() async throws {
        let environment = await makeEnvironment(plugin: try makePlugin(id: "a.alpha"))
        try await launchEnabled(environment, "a.alpha")

        let launchedPID = await environment.processHost.launchedPIDs.first
        let pids = await environment.coordinator.currentPids()
        #expect(pids == ["a.alpha": launchedPID])

        // A crash exit goes through the restart ladder (the test's nap is a no-op): the new process replaces the old pid as soon as it is born.
        await environment.processHost.simulateExitOfLastLaunch(status: 15)
        try await waitUntil {
            let pids = await environment.coordinator.currentPids()
            return pids.count == 1 && pids["a.alpha"] != launchedPID
        }
    }
}
