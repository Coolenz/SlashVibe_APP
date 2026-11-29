import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Process management: one record per plugin (process facts, connection state, retry bookkeeping). Enabled plugins stay
/// resident, and a dead process is restarted with backoff; after disabling the process disappears and is not relaunched; stopping completes when the process exits.
/// For the transition table see docs/modules/EmbeddedSystemIntegration/plugin-process-lifecycle.md "transition table".
/// This type depends only on the process hosting and engine resolution ports: the plugin and access point needed for launch, the stop request
/// (sending shutdown over the plugin connection), the enablement state and connection events are all passed in by orchestration, and their
/// sources are not retained here. The enablement state is fetched fresh at each transition and publish, with no copy: the only copy in memory is the one held by orchestration.
/// Stop timing and backoff both go through the injected nap; tests inject a no-op to eliminate wall-clock waits.
public actor DevicePluginProcessCoordinator {
    public struct Configuration: Sendable, Equatable {
        /// Crash-restart ladder, which loops after hitting the cap; reset to zero when the plugin is ready or manually restarted.
        public var restartBackoffSeconds: [TimeInterval] = [0.5, 1, 2, 4, 8, 10]
        /// Wait cap after shutdown is sent; on expiry it escalates to SIGTERM.
        public var shutdownGraceSeconds: TimeInterval = 2
        /// Wait cap since stopping began; on expiry it escalates to SIGKILL.
        public var stopTimeoutSeconds: TimeInterval = 5
        /// After this many consecutive crashes (never ready in between), automatic restart stops and it lands in "launch failed"; nil = no cap.
        public var crashLimit: Int?
        /// Deadline from process birth to ready; on expiry the process is stopped and lands in "launch failed"; nil = no deadline.
        public var readyTimeoutSeconds: TimeInterval?

        public init(
            restartBackoffSeconds: [TimeInterval] = [0.5, 1, 2, 4, 8, 10],
            shutdownGraceSeconds: TimeInterval = 2,
            stopTimeoutSeconds: TimeInterval = 5,
            crashLimit: Int? = nil,
            readyTimeoutSeconds: TimeInterval? = nil
        ) {
            self.restartBackoffSeconds = restartBackoffSeconds
            self.shutdownGraceSeconds = shutdownGraceSeconds
            self.stopTimeoutSeconds = stopTimeoutSeconds
            self.crashLimit = crashLimit
            self.readyTimeoutSeconds = readyTimeoutSeconds
        }
    }

    /// External inputs needed for one launch: the plugin (manifest and install directory) and the access point (address,
    /// token, config file path). Fetched fresh by orchestration at each launch; returning nil means this launch fails
    /// (which is the case when the connection server did not start).
    public struct LaunchInputs: Sendable {
        public let plugin: DiscoveredDevicePlugin
        public let accessPoint: PluginLinkAccessPoint

        public init(plugin: DiscoveredDevicePlugin, accessPoint: PluginLinkAccessPoint) {
            self.plugin = plugin
            self.accessPoint = accessPoint
        }
    }

    /// Connection state: an input to phase derivation, rewritten by connection events relayed by orchestration.
    private enum ConnectionReadiness: Equatable {
        case disconnected
        case connected
        case ready
    }

    /// Process facts: rewritten by events reported by process hosting, orthogonal to the enablement state.
    private enum ProcessFact: Equatable {
        case none
        case launching
        case alive(pid: Int32)
        case stopRequested(pid: Int32)
    }

    private enum Failure: Equatable {
        /// spawn failure (missing entry point, permissions) is a persistent fault: not retried.
        case launchFailed
        /// Engine not ready: a fixable environment problem, carrying a diagnosis.
        case engineNotReady(DevicePluginEngineIssue)
        /// The access point could not be obtained (the connection server did not start).
        case serviceUnavailable
        /// Consecutive crashes reached the cap; automatic restart stops.
        case crashLoop(crashes: Int)
        /// Not ready within the deadline after birth; it has been stopped.
        case notReady(timeoutSeconds: TimeInterval)

        var engineIssue: DevicePluginEngineIssue? {
            if case .engineNotReady(let issue) = self {
                return issue
            }
            return nil
        }

        var reported: DevicePluginLaunchFailure {
            switch self {
            case .launchFailed: .spawnFailed
            case .engineNotReady(let issue): .engineNotReady(issue)
            case .serviceUnavailable: .serviceUnavailable
            case .crashLoop(let crashes): .crashLoop(crashes: crashes)
            case .notReady(let seconds): .notReady(timeoutSeconds: seconds)
            }
        }
    }

    private struct Record {
        var fact: ProcessFact = .none
        var connection: ConnectionReadiness = .disconnected
        var retryCount = 0
        var failure: Failure?
        /// Non-nil means a launch is queued (backoff timer running).
        var backoffDelay: TimeInterval?
        /// The exit arrived before launch returned: held, and reconciled by pid after birth.
        var stagedExit: DevicePluginExitEvent?
        /// The stop request landed mid-launch: after the process is born it immediately takes the stop path.
        var stopOnBirth = false
        /// Stop on the removal path (uninstall, same-id replacement, host exit): the process is not auto-launched after exit,
        /// and orchestration releases it with reconcile after the new version is placed or rolled back.
        var relaunchHeld = false
        var backoffGeneration = 0
        var stopGeneration = 0
        /// Generation of the readiness timer: readiness and new process birth both advance it, and a late timer that does not match yields.
        var readyGeneration = 0
        var stopWaiters: [CheckedContinuation<Void, Never>] = []

        /// The phase is derived from the enablement state, process facts and connection state; enabled comes from the enablement state's synchronous read entry.
        func state(enabled: Bool) -> DevicePluginProcessState {
            guard enabled else {
                return DevicePluginProcessState(phase: .disabled)
            }
            if let failure {
                return DevicePluginProcessState(
                    phase: .launchFailed,
                    restartAttempt: retryCount,
                    engineIssue: failure.engineIssue,
                    failure: failure.reported)
            }
            let phase: DevicePluginProcessPhase
            switch fact {
            case .launching, .stopRequested:
                phase = .launching
            case .alive:
                switch connection {
                case .disconnected: phase = .waitingForConnection
                case .connected: phase = .initializing
                case .ready: phase = .running
                }
            case .none:
                if let backoffDelay {
                    phase = .restarting(nextDelaySeconds: backoffDelay)
                } else {
                    // Enabled, no process, nothing queued: the next transition launches immediately, so it does not appear externally.
                    phase = .launching
                }
            }
            return DevicePluginProcessState(phase: phase, restartAttempt: retryCount)
        }
    }

    private enum Event {
        /// The enablement state has been written to disk (user enabled or disabled, or released after replacement): converge to the current truth.
        case reconcile
        case restart
        case halt
        case birth(pid: Int32)
        /// Access point and engine are both ready but the plugin has been disabled: do not spawn, wrap up directly.
        case launchAborted
        case launchFailed
        case engineNotReady(DevicePluginEngineIssue)
        case serviceUnavailable
        case exit(DevicePluginExitEvent)
        case connected
        case ready
        case disconnected
        case heartbeatTimedOut
        case shutdownGraceElapsed(pid: Int32, generation: Int)
        case stopTimeout(pid: Int32, generation: Int)
        case backoffElapsed(generation: Int)
        case readyTimeout(pid: Int32, generation: Int)
    }

    private enum Effect {
        case launch
        /// Send shutdown via orchestration: the first stop level, giving the plugin a chance to clean up and exit on its own.
        case requestShutdown
        case terminate
        /// Forced termination after a stop timeout or heartbeat timeout.
        case forceTerminate(ForceTerminateReason)
        case startShutdownGraceTimer(pid: Int32, generation: Int)
        case startStopTimer(pid: Int32, generation: Int)
        case scheduleBackoff(delay: TimeInterval, generation: Int)
        case startReadyTimer(pid: Int32, generation: Int)
        case releaseStopWaiters
        case reportExit(status: Int32, crashed: Bool)
        /// Host-side event written to the plugin's output log: plugin authors can see it under "Output" on the management page.
        case hostNote(String)
    }

    private enum ForceTerminateReason: String {
        case stopTimeout = "plugin.stop timeout"
        case heartbeatTimeout = "plugin.heartbeat timeout"
    }

    private let processHost: any DevicePluginProcessHostPort
    private let engineResolver: any DevicePluginEngineResolverPort
    private let launchInputs: @Sendable (String) async -> LaunchInputs?
    /// Synchronous read entry for the enablement state; the source of truth is on the orchestration side, and this type keeps no copy.
    private let isEnabled: @Sendable (String) -> Bool
    private let requestShutdown: @Sendable (String) async -> Bool
    private let configuration: Configuration
    private let logHandler: @Sendable (String, LogLevel) -> Void
    private let hostNote: @Sendable (String, String) -> Void
    private let nap: @Sendable (TimeInterval) async throws -> Void

    private var records: [String: Record] = [:]
    private var stateContinuations: [UUID: AsyncStream<[String: DevicePluginProcessState]>.Continuation] = [:]
    private var shutdownGraceTimers: [String: Task<Void, Never>] = [:]
    private var stopTimers: [String: Task<Void, Never>] = [:]
    private var backoffTimers: [String: Task<Void, Never>] = [:]
    private var readyTimers: [String: Task<Void, Never>] = [:]
    private var stopAllWaiters: [CheckedContinuation<Void, Never>] = []
    private var stopAllDeadline: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?

    public init(
        processHost: any DevicePluginProcessHostPort,
        engineResolver: any DevicePluginEngineResolverPort,
        launchInputs: @escaping @Sendable (String) async -> LaunchInputs?,
        isEnabled: @escaping @Sendable (String) -> Bool,
        requestShutdown: @escaping @Sendable (String) async -> Bool,
        configuration: Configuration = Configuration(),
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in },
        hostNote: @escaping @Sendable (_ pluginID: String, _ text: String) -> Void = { _, _ in },
        nap: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.hostNote = hostNote
        self.processHost = processHost
        self.engineResolver = engineResolver
        self.launchInputs = launchInputs
        self.isEnabled = isEnabled
        self.requestShutdown = requestShutdown
        self.configuration = configuration
        self.logHandler = logHandler
        self.nap = nap
    }

    /// Current full state: the read outlet for snapshot assembly and host-exit wrap-up.
    public func currentStates() -> [String: DevicePluginProcessState] {
        var states: [String: DevicePluginProcessState] = [:]
        for (pluginID, record) in records {
            states[pluginID] = record.state(enabled: isEnabled(pluginID))
        }
        return states
    }

    /// Current process pid of each plugin: both alive and stopRequested (process still there, awaiting its exit) count
    /// as running. The management page's resource sampling fetches it on each tick; it is not a cross-section at publish time.
    public func currentPids() -> [String: Int32] {
        var pids: [String: Int32] = [:]
        for (pluginID, record) in records {
            switch record.fact {
            case .alive(let pid), .stopRequested(let pid): pids[pluginID] = pid
            case .none, .launching: break
            }
        }
        return pids
    }

    /// Creates a state subscription stream with its own buffer; a new subscriber immediately receives the current full state.
    public func makeStateStream() -> AsyncStream<[String: DevicePluginProcessState]> {
        let id = UUID()
        let initial = currentStates()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeStateContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    private func removeStateContinuation(_ id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }

    // MARK: - Commands

    /// Start consuming exit events from process hosting — the sole source of process facts. Idempotent on repeated calls.
    public func activate() {
        guard exitTask == nil else { return }
        let processHost = self.processHost
        exitTask = Task { [weak self] in
            for await event in processHost.exitEvents {
                await self?.handle(.exit(event), for: event.pluginID)
            }
        }
    }

    /// Claim an installed plugin: launch if enabled (host-startup autostart and default-enabled new installs both go through here),
    /// no process if disabled. Repeated claims are idempotent: a claimed plugin is not re-claimed because the enablement state changed;
    /// changing the enablement state goes through reconcile.
    public func adopt(_ pluginID: String) async {
        guard records[pluginID] == nil else { return }
        var record = Record()
        var effects: [Effect] = []
        if isEnabled(pluginID) {
            record.fact = .launching
            effects.append(.launch)
        }
        records[pluginID] = record
        publish()
        await run(effects, for: pluginID)
    }

    /// Converge by the current enablement state; the caller writes to disk first and then calls here. Enable: reset the retry count to zero, launch immediately if there is no process and
    /// no launch queued; if the process is alive or a stop has been requested, do nothing (the latter launches after exit).
    /// Disable: void a queued launch; if the process is alive request a stop, and if a launch is in progress wait until it is born and then immediately request
    /// a stop. Returns without waiting for the process to exit.
    public func reconcile(_ pluginID: String) async {
        await handle(.reconcile, for: pluginID)
    }

    /// User restart: reset the retry count to zero, void a queued launch, and leave the enablement state unchanged. If the process is alive or a
    /// stop was requested, stop first and launch immediately after exit; otherwise launch immediately. A disabled plugin has no process
    /// to restart and is left alone.
    public func restart(_ pluginID: String) async {
        await handle(.restart, for: pluginID)
    }

    /// Stop on the removal path (uninstall, same-id replacement): the same stop path as disabling, but the enablement
    /// state is not changed and it is not auto-launched after exit. Suspends until the process is gone (exit event arrives or launch fails).
    public func halt(_ pluginID: String) async {
        guard records[pluginID] != nil else { return }
        await handle(.halt, for: pluginID)
        await waitForProcessGone(pluginID)
    }

    /// Connection established: only advances the connection state, and does not reset the retry count — a successful connection does not count as stable.
    public func noteConnected(_ pluginID: String) async {
        await handle(.connected, for: pluginID)
    }

    /// Plugin ready: reset the retry count to zero; the next crash restarts from the shortest backoff.
    public func noteReady(_ pluginID: String) async {
        await handle(.ready, for: pluginID)
    }

    public func noteDisconnected(_ pluginID: String) async {
        await handle(.disconnected, for: pluginID)
    }

    /// Heartbeat timeout: the process is hung and is terminated; after the exit event arrives it is handled as dying on its own.
    public func noteHeartbeatTimedOut(_ pluginID: String) async {
        await handle(.heartbeatTimedOut, for: pluginID)
    }

    /// Clear the record after removal: orchestration must call it after halt returns, so disk operations are ordered after the process is gone.
    public func forget(_ pluginID: String) async {
        guard let record = records.removeValue(forKey: pluginID) else { return }
        cancelStopTimers(pluginID)
        backoffTimers.removeValue(forKey: pluginID)?.cancel()
        readyTimers.removeValue(forKey: pluginID)?.cancel()
        publish()
        for waiter in record.stopWaiters {
            waiter.resume()
        }
        releaseStopAllIfAllGone()
    }

    /// Stop everything on host exit: all plugins take the same stop path, waiting until the processes are gone. The wait cap is
    /// the stop timeout — processes still not exited at the deadline have already been escalated to SIGKILL by their own stop timers, and host
    /// exit no longer waits for their exit events (exit must not hang because of a process that does not respond to signals).
    public func stopAll() async {
        let pluginIDs = Array(records.keys)
        for pluginID in pluginIDs {
            await handle(.halt, for: pluginID)
        }
        guard records.values.contains(where: { $0.fact != .none }) else { return }
        await withCheckedContinuation { continuation in
            stopAllWaiters.append(continuation)
            scheduleStopAllDeadline()
        }
    }

    private func scheduleStopAllDeadline() {
        stopAllDeadline?.cancel()
        let nap = self.nap
        let timeout = configuration.stopTimeoutSeconds
        stopAllDeadline = Task { [weak self] in
            try? await nap(timeout)
            await self?.releaseStopAllWaiters()
        }
    }

    /// Release stopAll when all records are back to "no process".
    private func releaseStopAllIfAllGone() {
        guard !stopAllWaiters.isEmpty, records.values.allSatisfy({ $0.fact == .none }) else { return }
        releaseStopAllWaiters()
    }

    private func releaseStopAllWaiters() {
        guard !stopAllWaiters.isEmpty else { return }
        stopAllDeadline?.cancel()
        stopAllDeadline = nil
        let waiters = stopAllWaiters
        stopAllWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    // MARK: - Transitions

    private func handle(_ event: Event, for pluginID: String) async {
        guard let stored = records[pluginID] else { return }
        var record = stored
        let effects = transition(event, enabled: isEnabled(pluginID), on: &record)
        records[pluginID] = record
        publish()
        await run(effects, for: pluginID)
        releaseStopAllIfAllGone()
    }

    /// The sole entry for state changes: an event comes in, process facts are updated per the enablement state, and what to do is worked out.
    private func transition(_ event: Event, enabled: Bool, on record: inout Record) -> [Effect] {
        var effects: [Effect] = []
        switch event {
        case .reconcile:
            if enabled {
                record.retryCount = 0
                record.failure = nil
                record.relaunchHeld = false
                // Asked to stop mid-launch, so after birth it should have taken the stop path immediately: the user wants it running again,
                // so revoke that.
                record.stopOnBirth = false
                if record.fact == .none, record.backoffDelay == nil {
                    record.fact = .launching
                    effects.append(.launch)
                }
            } else {
                cancelBackoff(&record)
                requestStop(&record, effects: &effects)
            }
        case .restart:
            guard enabled else { break }
            record.retryCount = 0
            record.failure = nil
            // A process stopped by a readiness timeout is not auto-launched after exit; a user restart must be let through.
            record.relaunchHeld = false
            cancelBackoff(&record)
            switch record.fact {
            case .none:
                // No process (launch failed, mid-backoff, awaiting release after removal): launch immediately.
                record.relaunchHeld = false
                record.fact = .launching
                effects.append(.launch)
            case .launching, .alive, .stopRequested:
                requestStop(&record, effects: &effects)
            }
        case .halt:
            record.relaunchHeld = true
            cancelBackoff(&record)
            requestStop(&record, effects: &effects)
        case .birth(let pid):
            guard record.fact == .launching else { break }
            record.fact = .alive(pid: pid)
            record.readyGeneration += 1
            if configuration.readyTimeoutSeconds != nil {
                effects.append(.startReadyTimer(pid: pid, generation: record.readyGeneration))
            }
            if record.stopOnBirth {
                record.stopOnBirth = false
                requestStop(&record, effects: &effects)
            }
        case .launchAborted:
            guard record.fact == .launching else { break }
            record.fact = .none
            record.stopOnBirth = false
            effects.append(.releaseStopWaiters)
        case .launchFailed:
            record.fact = .none
            record.failure = .launchFailed
            clearLaunch(&record)
            effects.append(.releaseStopWaiters)
        case .engineNotReady(let issue):
            record.fact = .none
            record.failure = .engineNotReady(issue)
            clearLaunch(&record)
            effects.append(.releaseStopWaiters)
        case .serviceUnavailable:
            record.fact = .none
            record.failure = .serviceUnavailable
            clearLaunch(&record)
            effects.append(.releaseStopWaiters)
        case .exit(let event):
            switch record.fact {
            case .launching:
                // The exit arrived before launch returned: hold it first, then reconcile by pid after birth and go through the exit.
                record.stagedExit = event
            case .alive(let pid) where pid == event.pid:
                // Dying on its own (crash, or terminated after a heartbeat timeout): stopping always leaves the fact "stop requested"
                // first, and only then can the process exit with it, so any plugin reaching here must be enabled.
                record.fact = .none
                record.connection = .disconnected
                guard enabled else {
                    assertionFailure("When an alive plugin process exits on its own, the plugin must be enabled")
                    effects.append(.releaseStopWaiters)
                    break
                }
                record.retryCount += 1
                effects.append(.reportExit(status: event.terminationStatus, crashed: true))
                if let limit = configuration.crashLimit, record.retryCount >= limit {
                    record.failure = .crashLoop(crashes: record.retryCount)
                    cancelBackoff(&record)
                    effects.append(.hostNote(
                        "stopped restarting after \(record.retryCount) crashes in a row without becoming ready"))
                    effects.append(.releaseStopWaiters)
                    break
                }
                let delay = backoffDelay(afterAttempt: record.retryCount)
                record.backoffDelay = delay
                record.backoffGeneration += 1
                effects.append(.scheduleBackoff(delay: delay, generation: record.backoffGeneration))
            case .stopRequested(let pid) where pid == event.pid:
                record.fact = .none
                record.connection = .disconnected
                record.stopGeneration += 1
                effects.append(.releaseStopWaiters)
                effects.append(.reportExit(status: event.terminationStatus, crashed: false))
                if enabled, !record.relaunchHeld {
                    record.fact = .launching
                    effects.append(.launch)
                }
            default:
                // Late exit: the pid does not match the current process, discard.
                break
            }
        case .connected:
            // Connection state is meaningful only while the process is alive: once the process is gone, late events are discarded.
            guard case .alive = record.fact else { break }
            // A new connection re-handshakes and re-sends ready: the old connection's readiness does not carry over.
            record.connection = .connected
        case .ready:
            guard case .alive = record.fact else { break }
            record.connection = .ready
            record.retryCount = 0
            record.readyGeneration += 1
        case .disconnected:
            guard case .alive = record.fact else { break }
            record.connection = .disconnected
        case .heartbeatTimedOut:
            guard case .alive = record.fact else { break }
            record.connection = .disconnected
            effects.append(.forceTerminate(.heartbeatTimeout))
        case .shutdownGraceElapsed(let pid, let generation):
            guard generation == record.stopGeneration, record.fact == .stopRequested(pid: pid) else {
                break
            }
            effects.append(.terminate)
        case .stopTimeout(let pid, let generation):
            guard generation == record.stopGeneration, record.fact == .stopRequested(pid: pid) else {
                break
            }
            effects.append(.forceTerminate(.stopTimeout))
        case .readyTimeout(let pid, let generation):
            guard generation == record.readyGeneration, record.fact == .alive(pid: pid),
                  record.connection != .ready,
                  let timeout = configuration.readyTimeoutSeconds
            else {
                break
            }
            record.failure = .notReady(timeoutSeconds: timeout)
            // Not auto-launched after being stopped: the reason for not becoming ready is mostly a rejected handshake or protocol mismatch, and retrying would be the same.
            record.relaunchHeld = true
            effects.append(.hostNote("not ready within \(Int(timeout)) s; stopping the process"))
            requestStop(&record, effects: &effects)
        case .backoffElapsed(let generation):
            guard generation == record.backoffGeneration,
                    enabled,
                    record.fact == .none
            else {
                break
            }
            record.backoffDelay = nil
            record.fact = .launching
            effects.append(.launch)
        }
        return effects
    }

    /// Common segment of the stop path: an alive process enters "stop requested" and starts timing; one that is launching waits until
    /// it is born and stops immediately. Does nothing if a stop is already requested or there is no process.
    private func requestStop(_ record: inout Record, effects: inout [Effect]) {
        switch record.fact {
        case .alive(let pid):
            record.fact = .stopRequested(pid: pid)
            record.stopGeneration += 1
            let generation = record.stopGeneration
            // If the connection is alive, send shutdown first, giving the plugin a chance to clean up and exit on its own; if the connection is absent,
            // go straight to SIGTERM.
            if record.connection != .disconnected {
                effects.append(.requestShutdown)
                effects.append(.startShutdownGraceTimer(pid: pid, generation: generation))
            } else {
                effects.append(.terminate)
            }
            // Stop timing counts from the start of stopping and covers both levels above: if still not exited at expiry, escalate to SIGKILL.
            effects.append(.startStopTimer(pid: pid, generation: generation))
        case .launching:
            record.stopOnBirth = true
        case .stopRequested, .none:
            break
        }
    }

    /// Void a queued launch: the backoff generation advances, and a backoff task that has already woken and does not match yields.
    private func cancelBackoff(_ record: inout Record) {
        record.backoffDelay = nil
        record.backoffGeneration += 1
    }

    /// Wrap up one launch: all bookkeeping of the in-flight launch is cleared.
    private func clearLaunch(_ record: inout Record) {
        cancelBackoff(&record)
        record.stopOnBirth = false
        record.stagedExit = nil
        record.connection = .disconnected
    }

    private func run(_ effects: [Effect], for pluginID: String) async {
        for effect in effects {
            switch effect {
            case .releaseStopWaiters:
                releaseStopWaiters(pluginID)
            case .launch:
                await performLaunch(pluginID)
            case .requestShutdown:
                // The connection dropped only after stopping began: no need to wait out the grace, escalate directly to SIGTERM.
                let delivered = await requestShutdown(pluginID)
                if !delivered {
                    await processHost.terminate(pluginID: pluginID)
                }
            case .terminate:
                await processHost.terminate(pluginID: pluginID)
            case .forceTerminate(let reason):
                logHandler("\(reason.rawValue) id=\(pluginID) — sending SIGKILL", .warning)
                note(pluginID, "\(reason.rawValue); sending SIGKILL")
                await processHost.forceTerminate(pluginID: pluginID)
            case .startShutdownGraceTimer(let pid, let generation):
                scheduleShutdownGraceTimer(pluginID, pid: pid, generation: generation)
            case .startStopTimer(let pid, let generation):
                scheduleStopTimer(pluginID, pid: pid, generation: generation)
            case .scheduleBackoff(let delay, let generation):
                scheduleBackoff(pluginID, delay: delay, generation: generation)
            case .startReadyTimer(let pid, let generation):
                scheduleReadyTimer(pluginID, pid: pid, generation: generation)
            case .hostNote(let text):
                note(pluginID, text)
            case .reportExit(let status, let crashed):
                let attempt = records[pluginID]?.retryCount ?? 0
                logHandler(
                    "plugin.exited id=\(pluginID) status=\(status) restartAttempt=\(attempt)",
                    crashed ? .warning : .info)
                if crashed {
                    note(pluginID, "process exited with status \(status) (crash \(attempt) in a row)")
                }
            }
        }
    }

    // MARK: - Launch

    private func performLaunch(_ pluginID: String) async {
        guard records[pluginID]?.fact == .launching, isEnabled(pluginID) else {
            return
        }
        // Launch inputs are fetched fresh: the access point given by orchestration changes with the token and config path, and process management retains none of it.
        guard let inputs = await launchInputs(pluginID) else {
            logHandler("plugin.start rejected id=\(pluginID) reason=launch inputs unavailable", .error)
            note(pluginID, "plugin service unavailable; the plugin cannot start this run")
            await handle(.serviceUnavailable, for: pluginID)
            return
        }
        guard records[pluginID]?.fact == .launching else { return }
        guard isEnabled(pluginID) else {
            await handle(.launchAborted, for: pluginID)
            return
        }
        var environment = inputs.accessPoint.environment
        // BYOR: inject the harvested login PATH — the PATH inherited by GUI apps does not include Homebrew or other
        // user-installed locations, so the plugin's own script dependencies are filled in this way.
        environment["PATH"] = await engineResolver.pathEnvironment()
        let command: DevicePluginLaunchCommand
        if let requirement = inputs.plugin.manifest.engine {
            switch await engineResolver.resolve(requirement) {
            case .failed(let issue):
                logHandler("plugin.engine unresolved id=\(pluginID) issue=\(issue)", .warning)
                note(pluginID, "engine not ready: \(issue)")
                await handle(.engineNotReady(issue), for: pluginID)
                return
            case .resolved(let executablePath):
                records[pluginID]?.failure = nil
                command = DevicePluginLaunchCommand(plugin: inputs.plugin, enginePath: executablePath, absoluteEntry: false)
            }
        } else {
            command = DevicePluginLaunchCommand(plugin: inputs.plugin, enginePath: nil, absoluteEntry: false)
        }
        // A disable landing before spawn: the process does not exist yet, so the launch is simply voided without waiting for birth to kill it.
        guard records[pluginID]?.fact == .launching else { return }
        guard isEnabled(pluginID) else {
            await handle(.launchAborted, for: pluginID)
            return
        }
        do {
            let pid = try await processHost.launch(
                plugin: inputs.plugin, command: command, environment: environment)
            await handleBirth(pluginID, pid: pid)
        } catch {
            logHandler("plugin.launch failed id=\(pluginID) error=\(error)", .error)
            note(pluginID, "launch failed: \(error)")
            await handle(.launchFailed, for: pluginID)
        }
    }

    private func handleBirth(_ pluginID: String, pid: Int32) async {
        guard records[pluginID]?.fact == .launching else { return }
        let staged = records[pluginID]?.stagedExit
        records[pluginID]?.stagedExit = nil
        await handle(.birth(pid: pid), for: pluginID)
        logHandler("plugin.launched id=\(pluginID) pid=\(pid)", .info)
        if let staged, staged.pid == pid {
            await handle(.exit(staged), for: pluginID)
        }
    }

    // MARK: - Waiting and timing

    private func releaseStopWaiters(_ pluginID: String) {
        guard let waiters = records[pluginID]?.stopWaiters, !waiters.isEmpty else { return }
        records[pluginID]?.stopWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForProcessGone(_ pluginID: String) async {
        guard let record = records[pluginID], record.fact != .none else { return }
        await withCheckedContinuation { continuation in
            records[pluginID]?.stopWaiters.append(continuation)
        }
    }

    /// A new stop begins: all timers from the previous round are voided.
    private func cancelStopTimers(_ pluginID: String) {
        shutdownGraceTimers.removeValue(forKey: pluginID)?.cancel()
        stopTimers.removeValue(forKey: pluginID)?.cancel()
    }

    /// When a new stop begins, the previous round's timers are voided by generation (a mismatch yields); here only
    /// the one old task of its own is collected.
    private func scheduleShutdownGraceTimer(_ pluginID: String, pid: Int32, generation: Int) {
        shutdownGraceTimers[pluginID]?.cancel()
        let nap = self.nap
        let timeout = configuration.shutdownGraceSeconds
        shutdownGraceTimers[pluginID] = Task { [weak self] in
            do {
                try await nap(timeout)
            } catch {
                return
            }
            await self?.handle(.shutdownGraceElapsed(pid: pid, generation: generation), for: pluginID)
        }
    }

    private func scheduleStopTimer(_ pluginID: String, pid: Int32, generation: Int) {
        stopTimers[pluginID]?.cancel()
        let nap = self.nap
        let timeout = configuration.stopTimeoutSeconds
        stopTimers[pluginID] = Task { [weak self] in
            do {
                try await nap(timeout)
            } catch {
                return
            }
            await self?.handle(.stopTimeout(pid: pid, generation: generation), for: pluginID)
        }
    }

    private func scheduleBackoff(_ pluginID: String, delay: TimeInterval, generation: Int) {
        backoffTimers[pluginID]?.cancel()
        let nap = self.nap
        backoffTimers[pluginID] = Task { [weak self] in
            do {
                try await nap(delay)
            } catch {
                return
            }
            await self?.handle(.backoffElapsed(generation: generation), for: pluginID)
        }
    }

    private func scheduleReadyTimer(_ pluginID: String, pid: Int32, generation: Int) {
        guard let timeout = configuration.readyTimeoutSeconds else { return }
        readyTimers[pluginID]?.cancel()
        let nap = self.nap
        readyTimers[pluginID] = Task { [weak self] in
            do {
                try await nap(timeout)
            } catch {
                return
            }
            await self?.handle(.readyTimeout(pid: pid, generation: generation), for: pluginID)
        }
    }

    private func note(_ pluginID: String, _ text: String) {
        hostNote(pluginID, "[SlashVibe] \(text)")
    }

    private func backoffDelay(afterAttempt attempt: Int) -> TimeInterval {
        let ladder = configuration.restartBackoffSeconds
        guard !ladder.isEmpty else { return 0 }
        return ladder[min(max(attempt, 1) - 1, ladder.count - 1)]
    }

    // MARK: - Publishing

    private func publish() {
        let states = currentStates()
        for continuation in stateContinuations.values {
            continuation.yield(states)
        }
    }
}
