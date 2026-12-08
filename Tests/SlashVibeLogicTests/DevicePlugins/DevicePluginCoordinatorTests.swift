import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

// MARK: - Test stubs (this file is the single wiring point when the port shape evolves)

actor SnapshotCollector {
    private(set) var snapshots: [DevicePluginSnapshot] = []

    func collect(_ stream: AsyncStream<DevicePluginSnapshot>) {
        Task {
            for await snapshot in stream {
                await self.append(snapshot)
            }
        }
    }

    private func append(_ snapshot: DevicePluginSnapshot) {
        snapshots.append(snapshot)
    }

    func snapshotCount() -> Int {
        snapshots.count
    }

    func latest() -> DevicePluginSnapshot? {
        snapshots.last
    }

    func latestStatus(pluginID: String) -> DevicePluginStatus? {
        snapshots.last?.plugins.first(where: { $0.manifest.id == pluginID })
    }

    func latestProcessPhase(pluginID: String) -> DevicePluginProcessPhase? {
        latestStatus(pluginID: pluginID)?.process
    }

    /// The backoff delay recorded the last time it entered the restarting phase (the phase is transient, look for it in history).
    func latestRestartingDelay(pluginID: String) -> TimeInterval? {
        for snapshot in snapshots.reversed() {
            if case .restarting(let delay)? = snapshot.plugins.first(where: { $0.manifest.id == pluginID })?.process {
                return delay
            }
        }
        return nil
    }
}

private struct CoordinatorEnvironment {
    let coordinator: DevicePluginCoordinator
    let manifests: StubDevicePluginManifestSource
    let processHost: StubProcessHost
    let linkServer: StubLinkServer
    let enablement: StubDevicePluginEnablementStore
    let configStore: StubDevicePluginConfigStore
    let installer: StubDevicePluginInstaller
    let engineResolver: StubEngineResolver
    let collector: SnapshotCollector
}

// MARK: - Suite

// Enabled plugins are launched with host startup (plugin-process-lifecycle "Transition table"): in the environment below
// plugins are enabled by default and already running after start().
@Suite
struct DevicePluginCoordinatorTests {
    private func makePlugin(
        id: String,
        folder: String,
        config: [DevicePluginConfigField] = [],
        engine: DevicePluginEngineRequirement? = nil
    ) -> DiscoveredDevicePlugin {
        DiscoveredDevicePlugin(
            manifest: try! DevicePluginManifest(
                id: id, displayName: id, entry: "run.sh", config: config, version: "1.0.0", engine: engine),
            directory: URL(fileURLWithPath: "/tmp/plugins/\(folder)", isDirectory: true))
    }

    private func makeEnvironment(
        nap: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in }
    ) -> CoordinatorEnvironment {
        let manifests = StubDevicePluginManifestSource()
        let processHost = StubProcessHost()
        let linkServer = StubLinkServer()
        let enablement = StubDevicePluginEnablementStore()
        let configStore = StubDevicePluginConfigStore()
        let installer = StubDevicePluginInstaller()
        let engineResolver = StubEngineResolver()
        let coordinator = DevicePluginCoordinator(
            manifestSource: manifests,
            processHost: processHost,
            linkServer: linkServer,
            configStore: configStore,
            enablementStore: enablement,
            installer: installer,
            engineResolver: engineResolver,
            configuration: DevicePluginCoordinator.Configuration(restartBackoffSeconds: [0.5, 1]),
            nap: nap)
        return CoordinatorEnvironment(
            coordinator: coordinator,
            manifests: manifests,
            processHost: processHost,
            linkServer: linkServer,
            enablement: enablement,
            configStore: configStore,
            installer: installer,
            engineResolver: engineResolver,
            collector: SnapshotCollector())
    }

    /// Install/uninstall operations complete on "process exit": the stub process does not exit by itself, so it is reported by simulation while the operation is suspended.
    private func performWaitingForExit(
        _ processHost: StubProcessHost,
        pluginID: String,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ operation: @escaping @Sendable () async throws -> Void
    ) async throws {
        let terminatedBefore = await processHost.terminatedPluginIDs
            .filter { $0 == pluginID }
            .count
        let task = Task { try await operation() }
        try #require(
            await eventuallyHolds(
                "the plugin receives a terminate signal before exiting",
                sourceLocation: sourceLocation
            ) {
                await processHost.terminatedPluginIDs.filter { $0 == pluginID }.count > terminatedBefore
            },
            sourceLocation: sourceLocation)
        await processHost.simulateExit(pluginID: pluginID, status: 15)
        try await task.value
    }

    // MARK: - Host startup

    private func makeSpeechPlugin(id: String, engine: DevicePluginEngineRequirement? = nil) throws -> DiscoveredDevicePlugin {
        DiscoveredDevicePlugin(
            manifest: try DevicePluginManifest(
                id: id, kind: .speechRecognition, displayName: id, entry: "adapter.py",
                config: [
                    try DevicePluginConfigField(key: "apiKey", title: "Key", kind: .secret),
                    try DevicePluginConfigField(key: "model", title: "Model", kind: .choice(["standard", "agent-plan"])),
                    try DevicePluginConfigField(key: "endpoint", title: "Endpoint", kind: .string),
                ],
                version: "1.0.0", engine: engine),
            directory: URL(fileURLWithPath: "/tmp/plugins/\(id)", isDirectory: true))
    }

    /// A recognition plugin is not handed to process management (not launched, no access point taken), and the phase is on-demand start; launch parameters are fetched once per dictation:
    /// engine resolution happens only once, the Key goes through an environment variable, retained configuration items go into start; after being disabled, starting is refused, and after being enabled it resumes.
    @Test
    func speechPluginRunsOnDemandWithLaunchInputsFromItsConfig() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(try makeSpeechPlugin(id: "a.asr", engine: DevicePluginEngineRequirement(kind: .python))),
            .loaded(makePlugin(id: "b.device", folder: "device")),
        ])
        await environment.configStore.setStored(["apiKey": .string("k1"), "model": .string("agent-plan")], pluginID: "a.asr")
        await environment.engineResolver.setResolution(.resolved(executablePath: "/usr/bin/python3"))
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        let coordinator = environment.coordinator

        await coordinator.start()

        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.asr") == .onDemand }
        #expect(await environment.collector.latestProcessPhase(pluginID: "a.asr") == .onDemand)
        #expect(await environment.linkServer.admitted.map(\.pluginID) == ["b.device"])

        let launch = try await coordinator.launch(pluginID: "a.asr")
        #expect(launch.command == DevicePluginLaunchCommand(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["/tmp/plugins/a.asr/adapter.py"]))
        #expect(launch.environment["SLASHVIBE_API_KEY"] == "k1")
        #expect(launch.environment["PATH"] == "/usr/bin:/bin")
        #expect(launch.model == "agent-plan")
        #expect(launch.endpoint == nil)
        _ = try await coordinator.launch(pluginID: "a.asr")
        #expect(await environment.engineResolver.resolvedRequirements.count == 1)

        // The Key of a recognition plugin has leading and trailing whitespace trimmed before saving, and invisible or non-ASCII characters are rejected.
        await #expect(throws: DevicePluginConfigSaveError.self) {
            try await coordinator.setConfigValue(pluginID: "a.asr", key: "apiKey", value: .string("k\u{00DF}"))
        }
        try await coordinator.setConfigValue(pluginID: "a.asr", key: "apiKey", value: .string("  k2\n"))
        #expect(try await coordinator.launch(pluginID: "a.asr").environment["SLASHVIBE_API_KEY"] == "k2")

        try await coordinator.disablePlugin(pluginID: "a.asr")
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.asr") == .disabled })
        await #expect(throws: SpeechPluginLaunchError.disabled) { _ = try await coordinator.launch(pluginID: "a.asr") }
        try await coordinator.enablePlugin(pluginID: "a.asr")
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.asr") == .onDemand })

        await #expect(throws: SpeechPluginLaunchError.notSpeechPlugin) { _ = try await coordinator.launch(pluginID: "b.device") }
        await #expect(throws: SpeechPluginLaunchError.notInstalled) { _ = try await coordinator.launch(pluginID: "c.missing") }
        #expect(await environment.processHost.launchCount() == 1)
        await coordinator.stop()
    }

    /// A configuration that cannot be read must not be sent out as an empty Key; an engine that failed to resolve goes into the snapshot diagnostics, and is cleared on the next success.
    @Test
    func speechPluginLaunchRefusesUnreadableConfigAndReportsEngineIssue() async throws {
        let unreadable = makeEnvironment()
        await unreadable.manifests.setOutcomes([.loaded(try makeSpeechPlugin(id: "a.asr"))])
        await unreadable.configStore.setLoadError(.unreadable("bad"))
        await unreadable.coordinator.start()
        await #expect(throws: SpeechPluginLaunchError.configUnreadable) {
            _ = try await unreadable.coordinator.launch(pluginID: "a.asr")
        }
        await unreadable.coordinator.stop()

        let environment = makeEnvironment()
        let requirement = DevicePluginEngineRequirement(kind: .python, minimumVersion: "3.9")
        await environment.manifests.setOutcomes([.loaded(try makeSpeechPlugin(id: "a.asr", engine: requirement))])
        await environment.engineResolver.setResolution(.failed(.notFound(requirement: requirement)))
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        await environment.coordinator.start()
        await #expect(throws: SpeechPluginLaunchError.engineNotReady(.notFound(requirement: requirement))) {
            _ = try await environment.coordinator.launch(pluginID: "a.asr")
        }
        await eventuallyHolds("the snapshot reports the unresolved engine issue") {
            await environment.collector.latest()?.plugins.first?.engineIssue == .notFound(requirement: requirement)
        }

        await environment.engineResolver.setResolution(.resolved(executablePath: "/usr/bin/python3"))
        _ = try await environment.coordinator.launch(pluginID: "a.asr")
        await eventuallyHolds { await environment.collector.latest()?.plugins.first?.engineIssue == nil }
        await environment.coordinator.stop()
    }

    /// Plugins disabled at host startup are not launched, and all enabled ones are launched.
    @Test
    func hostStartLaunchesEnabledPluginsAndLeavesDisabledOnesAlone() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha")),
            .loaded(makePlugin(id: "b.off", folder: "off")),
        ])
        await environment.enablement.setDisabled(["b.off"])
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()

        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection }
        let latest = await environment.collector.latest()
        #expect(latest?.plugins.map(\.manifest.id) == ["a.alpha", "b.off"])
        #expect(await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection)
        #expect(await environment.collector.latestProcessPhase(pluginID: "b.off") == .disabled)
        // The access point is issued by the server at launch: only issued to the plugin being launched, and the token the plugin gets matches it.
        #expect(await environment.linkServer.admitted.map(\.pluginID) == ["a.alpha"])
        let token = await environment.linkServer.lastEndpoint(pluginID: "a.alpha")?.token
        let processEnvironment = await environment.processHost.environments.first
        #expect(processEnvironment?[PluginLinkAccessPoint.tokenEnvironmentKey] == token)
        #expect(processEnvironment?[PluginLinkAccessPoint.webSocketURLEnvironmentKey] == "ws://127.0.0.1:54321/")
        // The server is always up: runtime import needs to issue access points at any time.
        #expect(await environment.linkServer.startCalls == 1)
        await environment.coordinator.stop()
    }

    @Test
    func emptyScanStartsServerAndPublishesEmptySnapshot() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .failed(directoryName: "broken", error: .manifestMissing),
        ])
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()

        await eventuallyHolds { await environment.collector.latest()?.plugins.isEmpty == true }
        #expect(await environment.collector.latest()?.enablementLoadFailed == false)
        // The server is always up (including runs with zero plugins): runtime import is the normal install path, and the access point must be able to host at any time.
        #expect(await environment.linkServer.startCalls == 1)
        #expect(await environment.linkServer.admitted.isEmpty)
        #expect(await environment.processHost.launchCount() == 0)
        await environment.coordinator.stop()
    }

    @Test
    func unreadableEnablementFileStartsNothingAndIsReportedUntilTheUserToggles() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha")),
            .loaded(makePlugin(id: "b.beta", folder: "beta")),
        ])
        await environment.enablement.setLoadError(.unreadable("not a {\"disabled\": [...]} object"))
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()

        try #require(await eventuallyHolds { await environment.collector.latest()?.plugins.count == 2 })
        // If it cannot be read, no plugin is launched automatically: everything is presented as disabled for this run, and the page reports an error.
        #expect(await environment.processHost.launchCount() == 0)
        #expect(await environment.collector.latest()?.plugins.allSatisfy { $0.process == .disabled } == true)
        #expect(await environment.collector.latest()?.enablementLoadFailed == true)

        // The user enabling rewrites the file, and the error is withdrawn with it.
        try await environment.coordinator.enablePlugin(pluginID: "a.alpha")
        await eventuallyHolds { await environment.processHost.launchCount() == 1 }
        #expect(await environment.enablement.saves == [["b.beta"]])
        await eventuallyHolds { await environment.collector.latest()?.enablementLoadFailed == false }
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection }
        await environment.coordinator.stop()
    }

    @Test
    func serverStartFailureLandsEnabledPluginsInLaunchFailedAndRejectsCommands() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.linkServer.setStartError(.listenFailed("port"))
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()
        await environment.coordinator.restartPlugin(pluginID: "a.alpha")

        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .launchFailed }
        #expect(await environment.processHost.launchAttempts == 0)
        await environment.coordinator.stop()
    }

    // MARK: - Enable, disable and restart

    @Test
    func enablingADisabledPluginLaunchesItWhileRestartDoesNot() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.enablement.setDisabled(["a.alpha"])
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .disabled })

        // A disabled plugin has no process that can be restarted.
        await environment.coordinator.restartPlugin(pluginID: "a.alpha")
        // wait-exempt: a quiet period: restarting a disabled plugin starts no launch for 50 ms.
        for _ in 0..<50 {
            if await environment.processHost.launchCount() != 0 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 0)

        try await environment.coordinator.enablePlugin(pluginID: "a.alpha")
        await eventuallyHolds { await environment.processHost.launchCount() == 1 }
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection }
        #expect(await environment.enablement.saves == [[]])
        await environment.coordinator.stop()
    }

    @Test
    func disableSendsShutdownBeforeSignalsAndKeepsThePluginDisabled() async throws {
        // The stop timer is suspended: this case only pins "send shutdown first" -- the signal comes only when the grace period expires.
        let environment = makeEnvironment(
            nap: { _ in
                // wait-exempt: holds the injected nap suspended until the timer task is cancelled.
                while true {
                    try await Task.sleep(for: .seconds(60))
                }
            })
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        await environment.linkServer.emit(.connected(pluginID: "a.alpha"))
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .initializing })

        try await environment.coordinator.disablePlugin(pluginID: "a.alpha")

        // The connection is alive: shutdown is sent first, no signal; the UI immediately shows disabled, and the enablement state is written to disk.
        try #require(await eventuallyHolds { await environment.linkServer.shutdownRequests == ["a.alpha"] })
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .disabled })
        #expect(await environment.enablement.saves == [["a.alpha"]])

        // After the plugin exits by itself it does not come back; repeated disabling is idempotent.
        await environment.processHost.simulateExit(pluginID: "a.alpha", status: 0)
        try await environment.coordinator.disablePlugin(pluginID: "a.alpha")
        await eventuallyHolds { await environment.coordinator.currentPids().isEmpty }
        // wait-exempt: a quiet period: after exit a disabled plugin neither relaunches nor gets terminated for 100 ms.
        for _ in 0..<100 {
            let launched = await environment.processHost.launchCount()
            let terminated = await environment.processHost.terminatedPluginIDs
            if launched != 1 || !terminated.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
        await environment.coordinator.stop()
    }

    @Test
    func disableClearsTheBadgeAndIgnoresLateBadgesUntilReEnabled() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        await environment.linkServer.emit(.connected(pluginID: "a.alpha"))
        await environment.linkServer.emitPage(.badge(pluginID: "a.alpha", text: "3"))
        try #require(await eventuallyHolds { await environment.collector.latestStatus(pluginID: "a.alpha")?.badge == "3" })

        try await environment.coordinator.disablePlugin(pluginID: "a.alpha")
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .disabled })
        #expect(await environment.collector.latestStatus(pluginID: "a.alpha")?.badge == nil)

        // A badge that arrives late before the process exits is not accepted, and re-enabling does not bring back the old badge.
        await environment.linkServer.emitPage(.badge(pluginID: "a.alpha", text: "4"))
        try await Task.sleep(for: .milliseconds(100))
        await environment.processHost.simulateExit(pluginID: "a.alpha", status: 0)
        try await environment.coordinator.enablePlugin(pluginID: "a.alpha")
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 2 })
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection })
        // wait-exempt: a quiet period: no stale badge reappears on the snapshot for 100 ms after re-enabling.
        for _ in 0..<100 {
            if await environment.collector.latestStatus(pluginID: "a.alpha")?.badge != nil { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.collector.latestStatus(pluginID: "a.alpha")?.badge == nil)
        await environment.coordinator.stop()
    }

    @Test
    func enablementWriteFailureLeavesThePluginRunning() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.enablement.setSaveError(.unwritable("disk full"))

        // Write to disk failed: the command as a whole does not take effect, the plugin keeps running as usual, and the error is reported to the caller.
        await #expect(throws: DevicePluginEnablementStoreError.self) {
            try await environment.coordinator.disablePlugin(pluginID: "a.alpha")
        }
        #expect(await environment.enablement.saves.isEmpty)
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
        #expect(await environment.processHost.launchCount() == 1)
        await environment.coordinator.stop()
    }

    @Test
    func heartbeatTimeoutKillsThePluginAndItRestartsAfterBackoff() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })

        await environment.linkServer.emit(.heartbeatTimedOut(pluginID: "a.alpha"))
        try #require(await eventuallyHolds { await environment.processHost.forceTerminatedPluginIDs == ["a.alpha"] })

        // After exit, restart according to crash backoff (a no-op nap relaunches immediately).
        await environment.processHost.simulateExitOfLastLaunch(status: 9)
        await eventuallyHolds { await environment.processHost.launchCount() == 2 }
        await environment.coordinator.stop()
    }

    // MARK: - Process exit

    @Test
    func persistentSpawnFailureLandsLaunchFailedUntilRestarted() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.processHost.setLaunchError(.entryNotFound("/tmp/missing"))
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()

        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .launchFailed })
        // wait-exempt: a quiet period: a persistent spawn failure triggers no automatic retry for 100 ms.
        for _ in 0..<100 {
            let attempts = await environment.processHost.launchAttempts
            let saves = await environment.enablement.saves
            if attempts != 1 || !saves.isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        // A persistent failure is not retried automatically: only when the user clicks restart does it start over, and the enablement state does not change.
        #expect(await environment.processHost.launchAttempts == 1)
        #expect(await environment.enablement.saves.isEmpty)

        await environment.processHost.setLaunchError(nil)
        await environment.coordinator.restartPlugin(pluginID: "a.alpha")
        await eventuallyHolds { await environment.processHost.launchCount() == 1 }
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection }
        await environment.coordinator.stop()
    }

    @Test
    func stopTerminatesEverythingAndFreezesRestarts() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        await environment.coordinator.stop()

        // After stop, events are no longer consumed and restarts no longer happen: the count is frozen.
        let frozenCount = await environment.processHost.launchCount()
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        // wait-exempt: a quiet period: after stop an exit event triggers no relaunch for 100 ms.
        for _ in 0..<100 {
            if await environment.processHost.launchCount() != frozenCount { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == frozenCount)
        #expect(await environment.linkServer.stopped == true)
        // Repeated stop is idempotent.
        await environment.coordinator.stop()
    }

    // MARK: - Configuration surface

    private func makeGreetingField(defaultValue: DevicePluginConfigValue? = .string("hello")) throws -> DevicePluginConfigField {
        try DevicePluginConfigField(key: "greeting", title: "Greeting", kind: .string, defaultValue: defaultValue)
    }

    @Test
    func startMaterializesEffectiveConfigAndInjectsPathOnLaunch() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField()])),
        ])
        await environment.configStore.setStored(["greeting": .string("old")], pluginID: "a.alpha")

        await environment.coordinator.start()

        // Materialization follows the scan: existing values are kept, and path injection matches the store's derivation.
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        let saved = await environment.configStore.lastSavedValues(pluginID: "a.alpha")
        #expect(saved == ["greeting": .string("old")])
        let inputs = await environment.coordinator.configInputs()
        #expect(inputs.map(\.pluginID) == ["a.alpha"])
        #expect(inputs.first?.values["greeting"] == .string("old"))
        let expectedConfigPath = environment.configStore.fileURL(pluginID: "a.alpha").path
        let processEnvironment = await environment.processHost.environments.first
        #expect(processEnvironment?[PluginLinkAccessPoint.configFileEnvironmentKey] == expectedConfigPath)
        await environment.coordinator.stop()
    }

    @Test
    func restartPluginRelaunchesImmediatelyWithoutBackoffPenalty() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField()])),
        ])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.restartPlugin(pluginID: "a.alpha")
        #expect(await environment.processHost.terminatedPluginIDs == ["a.alpha"])
        // The stub's terminate produces no event; the terminationHandler report is simulated.
        await environment.processHost.simulateExitOfLastLaunch(status: 0)
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 2 })
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.alpha") == .waitingForConnection })

        // A manual restart does not advance the retry count: a real crash afterwards still takes the first step of the ladder, 0.5.
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        await eventuallyHolds { await environment.collector.latestRestartingDelay(pluginID: "a.alpha") != nil }
        #expect(await environment.collector.latestRestartingDelay(pluginID: "a.alpha") == 0.5)
        await environment.coordinator.stop()
    }

    @Test
    func restartDuringBackoffSupersedesTheDelayedRelaunch() async throws {
        // A nap that never returns on its own (a long sleep in slices, throwing on cancellation) suspends the crash backoff:
        // only the invalidation path of a manual restart can launch immediately.
        let environment = makeEnvironment(
            nap: { _ in
                // wait-exempt: holds the injected nap suspended until the timer task is cancelled.
                while true {
                    try await Task.sleep(for: .seconds(60))
                }
            })
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField()])),
        ])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })

        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try #require(await eventuallyHolds { await environment.coordinator.runtimeInfo().crashRestarts["a.alpha"] == 1 })
        // wait-exempt: a quiet period: while backoff is suspended no relaunch happens for 100 ms.
        for _ in 0..<100 {
            if await environment.processHost.launchCount() != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 1)

        await environment.coordinator.restartPlugin(pluginID: "a.alpha")
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 2 })
        // A full stop must not wait for the stop timeout while the backoff is pending: first let the process leave.
        await environment.processHost.simulateExit(pluginID: "a.alpha", status: 1)
        await environment.coordinator.stop()
    }

    // MARK: - Plugin logs

    @Test
    func logBufferTrimsToCapacityKeepingTheNewestLines() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])

        await environment.coordinator.start()
        // The capacity contract pins 1000 lines: over the limit, the oldest are dropped.
        await environment.processHost.simulateOutput(
            DevicePluginOutputEvent(
                pluginID: "a.alpha",
                stream: .standardOutput,
                lines: (0..<1250).map { "line-\($0)" }))

        await eventuallyHolds { await environment.coordinator.pluginLogLines(for: "a.alpha").count == 1000 }
        let lines = await environment.coordinator.pluginLogLines(for: "a.alpha")
        #expect(lines.first?.text == "line-250")
        #expect(lines.last?.text == "line-1249")
        await environment.coordinator.stop()
    }

    @Test
    func clearPluginLogLinesDropsHistoryButKeepsCollecting() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])

        await environment.coordinator.start()
        await environment.processHost.simulateOutput(DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["before"]))
        try #require(await eventuallyHolds { await environment.coordinator.pluginLogLines(for: "a.alpha").count == 1 })

        await environment.coordinator.clearPluginLogLines(for: "a.alpha")
        #expect(await environment.coordinator.pluginLogLines(for: "a.alpha").isEmpty)

        await environment.processHost.simulateOutput(DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["after"]))
        await eventuallyHolds { await environment.coordinator.pluginLogLines(for: "a.alpha").map(\.text) == ["after"] }
        await environment.coordinator.stop()
    }

    @Test
    func logLinesSurviveCrashRestartWithinHostRun() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])

        await environment.coordinator.start()
        // Launch after host startup is asynchronous: wait for the process to be born, so the exit event has somewhere to land.
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.processHost.simulateOutput(DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["run-1"]))
        try #require(await eventuallyHolds { await environment.coordinator.pluginLogLines(for: "a.alpha").count == 1 })

        // After crash backoff (a no-op nap relaunches immediately) output keeps accumulating -- the buffer is per plugin, not per process instance.
        await environment.processHost.simulateExitOfLastLaunch(status: 1)
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 2 })
        await environment.processHost.simulateOutput(DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["run-2"]))
        // The host-side exit record and the plugin output go into the same buffer, so the author can see between which two pieces of output the crash occurred.
        try #require(await eventuallyHolds { await environment.coordinator.pluginLogLines(for: "a.alpha").count == 3 })
        let lines = await environment.coordinator.pluginLogLines(for: "a.alpha").map(\.text)
        #expect(lines.first == "run-1")
        #expect(lines.last == "run-2")
        #expect(lines[1].hasPrefix("[SlashVibe] process exited with status 1"))
        await environment.coordinator.stop()
    }

    @Test(.bug(id: "stop-left-a-late-log-line-behind",
               "A log line written while stop() runs, such as the SIGKILL note of the stop timeout, lands in the buffer after it was cleared"))
    func stopClearsPluginLogs() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.alpha", folder: "alpha"))])

        await environment.coordinator.start()
        // The plugin is a running process, so stop() has a process to end: the stub never exits by itself, so stop() ends it by the stop
        // timeout, which writes a note into the log while stop() is still running.
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.processHost.simulateOutput(DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["line"]))
        try #require(await eventuallyHolds { await environment.coordinator.pluginLogLines(for: "a.alpha").count == 1 })

        await environment.coordinator.stop()
        #expect(await environment.coordinator.pluginLogLines(for: "a.alpha").isEmpty)
    }

    // MARK: - Asset package install/uninstall

    @Test
    func installOverSameIDResumesRunningAndKeepsConfig() async throws {
        let environment = makeEnvironment()
        let field = try DevicePluginConfigField(key: "greeting", title: "Greeting", kind: .string)
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.dup", folder: "dup", config: [field])),
        ])
        await environment.configStore.setStored(["greeting": .string("User-modified value")], pluginID: "a.dup")
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        // Upgrade package: the same id with a new version, declaring the same configuration item -- existing user values are kept under the convergence rules.
        try await environment.installer.setDraft(id: "a.dup", version: "2.0.0", config: [field])

        try await performWaitingForExit(environment.processHost, pluginID: "a.dup") {
            _ = try await environment.coordinator.installPackage(archiveURL: URL(fileURLWithPath: "/tmp/pkg-v2.zip"))
        }

        // Replacement stops the old process first; commit carries replacing.
        let commits = await environment.installer.commits
        #expect(commits.count == 1)
        #expect(commits.first?.pluginID == "a.dup")
        #expect(commits.first?.replacing == true)
        await eventuallyHolds { await environment.processHost.terminatedPluginIDs.contains("a.dup") }
        // An upgrade does not interrupt use: a plugin that was enabled before replacement continues running with the new version immediately.
        await eventuallyHolds { await environment.processHost.launchCount() == 2 }
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.dup") == .waitingForConnection }
        let saved = await environment.configStore.lastSavedValues(pluginID: "a.dup")
        #expect(saved?["greeting"] == .string("User-modified value"))
        // Same-id replacement does not touch the enablement state.
        #expect(await environment.enablement.saves.isEmpty)
        await environment.coordinator.stop()
    }

    /// A same-id import asks first: if not agreed, the installed version is kept, the process is not stopped, and nothing is placed.
    @Test
    func declinedReplaceKeepsTheInstalledVersionRunning() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.keep", folder: "keep"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        try await environment.installer.setDraft(id: "a.keep", version: "2.0.0")

        let installed = try await environment.coordinator.installPackage(
            archiveURL: URL(fileURLWithPath: "/tmp/pkg-v2.zip"), confirmReplace: { _, incoming in
                incoming.version != "2.0.0"
            })

        #expect(installed == nil)
        #expect(await environment.installer.commits.isEmpty)
        #expect(await environment.processHost.terminatedPluginIDs.isEmpty)
        await environment.coordinator.stop()
    }

    @Test
    func installOverADisabledPluginKeepsItDisabled() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.off", folder: "off"))])
        await environment.enablement.setDisabled(["a.off"])
        await environment.coordinator.start()
        try await environment.installer.setDraft(id: "a.off", version: "2.0.0")

        _ = try await environment.coordinator.installPackage(archiveURL: URL(fileURLWithPath: "/tmp/pkg-v2.zip"))

        // wait-exempt: a quiet period: replacing a disabled plugin starts no launch for 100 ms.
        for _ in 0..<100 {
            if await environment.processHost.launchCount() != 0 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(await environment.processHost.launchCount() == 0)
        #expect(await environment.enablement.saves.isEmpty)
        #expect(await environment.installer.commits.first?.replacing == true)
        await environment.coordinator.stop()
    }

    @Test
    func installNewPackageLaunchesThePluginAtOnce() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([])
        await environment.coordinator.start()
        try await environment.installer.setDraft(id: "a.fresh", version: "1.0.0")

        let pluginID = try await environment.coordinator.installPackage(archiveURL: URL(fileURLWithPath: "/tmp/pkg.zip"))

        #expect(pluginID == "a.fresh")
        await eventuallyHolds { await environment.processHost.launchCount() == 1 }
        // A new install is enabled by default: the enablement state file is not written.
        #expect(await environment.enablement.saves.isEmpty)
        await environment.coordinator.stop()
    }

    @Test
    func installCommitFailureKeepsOldRegistrationAndResumesRunning() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.old", folder: "old"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        try await environment.installer.setDraft(id: "a.old", version: "2.0.0")
        await environment.installer.setCommitError(.installFailed("disk full"))

        let installTask = Task {
            try await environment.coordinator.installPackage(archiveURL: URL(fileURLWithPath: "/tmp/pkg.zip"))
        }
        let terminatedBefore = await environment.processHost.terminatedPluginIDs.count
        try #require(await eventuallyHolds { await environment.processHost.terminatedPluginIDs.count > terminatedBefore })
        await environment.processHost.simulateExit(pluginID: "a.old", status: 15)
        await #expect(throws: DevicePluginInstallError.self) {
            _ = try await installTask.value
        }

        // The old plugin stays registered as is: identity, directory and version unchanged; the old directory has been rolled back and the old process is pulled back onto the running surface.
        await eventuallyHolds { await environment.collector.latest()?.plugins.count == 1 }
        let status = await environment.collector.latest()?.plugins.first
        #expect(status?.manifest.id == "a.old")
        #expect(status?.manifest.version == "1.0.0")
        await eventuallyHolds { await environment.processHost.launchCount() == 2 }
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.old") == .waitingForConnection }
        await environment.coordinator.stop()
    }

    @Test
    func uninstallStopsProcessClearsStateAndRevokesToken() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.gone", folder: "gone")),
            .loaded(makePlugin(id: "b.off", folder: "off")),
        ])
        await environment.enablement.setDisabled(["b.off"])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })

        try await performWaitingForExit(environment.processHost, pluginID: "a.gone") {
            try await environment.coordinator.uninstallPlugin(pluginID: "a.gone")
        }
        try await environment.coordinator.uninstallPlugin(pluginID: "b.off")

        #expect(await environment.installer.uninstalls.map(\.pluginID) == ["a.gone", "b.off"])
        // Revoke the token after removal.
        #expect(await environment.linkServer.revokedPluginIDs == ["a.gone", "b.off"])
        // Uninstall removes the id from the disabled list: reinstalling the same id is treated as a new install.
        #expect(await environment.enablement.saves == [[]])
        // Idempotent: an unknown id is silent.
        try await environment.coordinator.uninstallPlugin(pluginID: "a.gone")
        #expect(await environment.installer.uninstalls.count == 2)
        await environment.coordinator.stop()
    }

    @Test
    func uninstallWaitsForProcessExitBeforeDeletingDirectory() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.gone", folder: "gone"))])
        await environment.coordinator.start()
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })

        let uninstallTask = Task { try await environment.coordinator.uninstallPlugin(pluginID: "a.gone") }
        try #require(await eventuallyHolds { await environment.processHost.terminatedPluginIDs.contains("a.gone") })
        // The process has not exited yet: neither the directory nor the token is touched.
        #expect(await environment.installer.uninstalls.isEmpty)
        #expect(await environment.linkServer.revokedPluginIDs.isEmpty)

        await environment.processHost.simulateExit(pluginID: "a.gone", status: 15)
        try await uninstallTask.value
        #expect(await environment.installer.uninstalls.map(\.pluginID) == ["a.gone"])
        #expect(await environment.linkServer.revokedPluginIDs == ["a.gone"])
        await environment.coordinator.stop()
    }

    // MARK: - Engine resolution (startup diagnostics)

    @Test
    func engineIssueLandsLaunchFailedWithDiagnosticUntilTheEnvironmentIsFixed() async throws {
        let environment = makeEnvironment()
        let requirement = DevicePluginEngineRequirement(kind: .node, minimumVersion: "22")
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.script", folder: "script", engine: requirement)),
        ])
        await environment.engineResolver.setResolution(.failed(.notFound(requirement: requirement)))
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())

        await environment.coordinator.start()

        await eventuallyHolds { await environment.collector.latestStatus(pluginID: "a.script")?.engineIssue != nil }
        await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "a.script") == .launchFailed }
        #expect(await environment.processHost.launchAttempts == 0)
        #expect(await environment.collector.latestStatus(pluginID: "a.script")?.engineIssue == .notFound(requirement: requirement))

        // Retry after the environment is repaired: if resolution passes it launches normally and the diagnostics are cleared.
        await environment.engineResolver.setResolution(.resolved(executablePath: "/usr/local/bin/node"))
        await environment.coordinator.restartPlugin(pluginID: "a.script")
        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        let command = await environment.processHost.launchCommands.first
        #expect(command?.executableURL.path == "/usr/local/bin/node")
        #expect(command?.arguments == ["run.sh"])
        await eventuallyHolds { await environment.collector.latestStatus(pluginID: "a.script")?.engineIssue == nil }
        await environment.coordinator.stop()
    }

    @Test
    func selfContainedPluginLaunchesEntryDirectlyWithInjectedPath() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.binary", folder: "binary"))])
        await environment.engineResolver.setSearchPath("/opt/homebrew/bin:/usr/local/bin")
        await environment.coordinator.start()

        try #require(await eventuallyHolds { await environment.processHost.launchCount() == 1 })
        let command = await environment.processHost.launchCommands.first
        #expect(command?.arguments.isEmpty == true)
        #expect(command?.executableURL.lastPathComponent == "run.sh")
        let processEnvironment = await environment.processHost.environments.first
        // BYOR: the harvested PATH is injected into the plugin subprocess (the default PATH of a GUI app does not include the user's install locations).
        #expect(processEnvironment?["PATH"] == "/opt/homebrew/bin:/usr/local/bin")
        await environment.coordinator.stop()
    }

    @Test
    func displayCandidatesListEnabledPluginsByDisplayName() async throws {
        let environment = makeEnvironment()
        let alpha = DiscoveredDevicePlugin(
            manifest: try DevicePluginManifest(
                id: "a.alpha", displayName: "Zeta", entry: "run.sh", version: "1.0.0"),
            directory: URL(fileURLWithPath: "/tmp/plugins/alpha", isDirectory: true))
        let beta = DiscoveredDevicePlugin(
            manifest: try DevicePluginManifest(
                id: "b.beta", displayName: "Alpha", entry: "run.sh", version: "1.0.0"),
            directory: URL(fileURLWithPath: "/tmp/plugins/beta", isDirectory: true))
        await environment.manifests.setOutcomes([.loaded(alpha), .loaded(beta)])
        // A disabled plugin does not enter the KEY4 loop.
        await environment.enablement.setDisabled(["b.beta"])
        await environment.coordinator.start()

        let expected = [DisplayCandidate(pluginID: "a.alpha", displayName: "Zeta")]
        await eventuallyHolds { await environment.coordinator.displayCandidates() == expected }
        #expect(await environment.coordinator.displayCandidates() == expected)
        await environment.coordinator.stop()
    }

    /// A speech recognition plugin has no device screen. Enabled, it is still no KEY4 display-source candidate: switched to, the device
    /// could only show its name (docs/modules/Plugins/plugin-package-v1.md "Plugin Kind (`kind`)").
    @Test(.bug(id: "speech-plugin-in-key4-display-cycle",
               "An enabled speech recognition plugin was a KEY4 display-source candidate"))
    func displayCandidatesLeaveOutEnabledSpeechRecognitionPlugins() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.device", folder: "device")),
            .loaded(try makeSpeechPlugin(id: "b.asr")),
        ])
        await environment.collector.collect(await environment.coordinator.makeSnapshotStream())
        await environment.coordinator.start()
        // The precondition of the assertion: the recognition plugin is enabled (on-demand is an enabled phase).
        try #require(await eventuallyHolds { await environment.collector.latestProcessPhase(pluginID: "b.asr") == .onDemand })
        #expect(await environment.collector.latestProcessPhase(pluginID: "b.asr") == .onDemand)

        let expected = [DisplayCandidate(pluginID: "a.device", displayName: "a.device")]
        await eventuallyHolds { await environment.coordinator.displayCandidates() == expected }
        #expect(await environment.coordinator.displayCandidates() == expected)
        await environment.coordinator.stop()
    }
}
