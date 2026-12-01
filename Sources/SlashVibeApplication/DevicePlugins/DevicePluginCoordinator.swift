import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Plugin orchestration: call ordering and the management page snapshot. Orchestration has no business source of truth of its own — the manifest, scan failures,
/// effective config values and enablement state come from assets and config (`DevicePluginAssetCoordinator`); phase and
/// failure reasons come from process management (`DevicePluginProcessCoordinator`; connection state is one of its derived
/// inputs, and orchestration only relays connection-server events); the device side (the holder of the on-screen display, the microphone listener list)
/// belongs to the two device services, and orchestration takes no part in arbitration.
/// Enabled means resident (ADR 0007 decision 7): enabled plugins are launched with the host, and the user enables or disables them on the main UI's
/// "Plugin Management" page; on host exit stop() stops all of them. Tokens are minted per host run and not persisted
/// (decision 5): the connection server issues the access point at launch and revokes it on removal.
/// The three stop levels are shutdown, SIGTERM, SIGKILL (plugin-process-lifecycle "stop
/// semantics"): sending shutdown belongs here — process management depends only on the process hosting and engine resolution ports,
/// and the stop request is assembled here with the connection server and handed to it.
/// Install/uninstall ordering is orchestration's responsibility: first stop the process (`halt`, no auto-launch after exit), then touch the disk;
/// a successful replacement continues with the new version and a failed one restores the old version, both released after placement.
/// Plugin output is collected by `DevicePluginLogBuffer` into a per-plugin in-memory ring buffer: kept across plugin start/stop,
/// cleared when the host exits, never written to disk; the read side uses a separate log change stream and does not enter the snapshot channel — logs are high-frequency data
/// and must not drive snapshot publishing line by line.
/// The in-App page channel (plugin-link-v1 "in-App pages") belongs here: plugin → page messages are dispatched via
/// `makePagePostStream`, and page → plugin messages are relayed via `sendPageMessage`; the sidebar badge is
/// reported by the plugin over the same channel and delivered with the snapshot.
public actor DevicePluginCoordinator {
    /// Runtime facts outside the snapshot (the snapshot is a Domain type, and its fields are not extended for the management page's display needs):
    /// plugin management reads them to show uptime and crash-restart counts; the display source is published by
    /// `DevicePluginDisplayCoordinator`'s own state stream, not here. Updated before each snapshot is published, so what a subscriber fetches after receiving a snapshot is the value of that same moment.
    public struct RuntimeInfo: Sendable, Equatable {
        /// Time of the most recent entry into running (the phase change moment observed by this host); plugins not running are not in the table.
        public var runningSince: [String: Date]
        /// Number of times it entered crash backoff (restarting) in this host run; cleared when the plugin is deregistered.
        public var crashRestarts: [String: Int]

        public init(
            runningSince: [String: Date] = [:], crashRestarts: [String: Int] = [:]
        ) {
            self.runningSince = runningSince
            self.crashRestarts = crashRestarts
        }
    }

    public struct Configuration: Sendable, Equatable {
        /// Crash-restart ladder, which loops after hitting the cap; reset to zero when the plugin is ready or manually restarted.
        public var restartBackoffSeconds: [TimeInterval] = [0.5, 1, 2, 4, 8, 10]
        /// Wait cap after shutdown is sent; on expiry it escalates to SIGTERM.
        public var shutdownGraceSeconds: TimeInterval = 2
        /// Wait cap since stopping began; on expiry it escalates to SIGKILL.
        public var stopTimeoutSeconds: TimeInterval = 5
        /// Consecutive-crash cap and readiness deadline, see `DevicePluginProcessCoordinator.Configuration`; nil = disabled.
        public var crashLimit: Int?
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

    private let processHost: any DevicePluginProcessHostPort
    private let linkServer: any DevicePluginLinkServerPort
    private let engineResolver: any DevicePluginEngineResolverPort
    private let assets: DevicePluginAssetCoordinator
    private let configuration: Configuration
    private let logHandler: @Sendable (String, LogLevel) -> Void
    /// Sleep surface for restart delays and stop timers: real clock by default; tests inject a no-op to eliminate wall-clock waits.
    private let nap: @Sendable (TimeInterval) async throws -> Void
    /// App UI language, injected into launched plugins at startup and broadcast to plugins that declared pages when it changes.
    private var language: String?
    /// Plugin private data directory (absolute path after creation); nil = not delivered.
    private let dataDirectory: (@Sendable (String) -> String?)?
    /// Uptime clock: wall clock by default, injected by tests.
    private let now: @Sendable () -> Date

    /// Process management: launch inputs are fetched fresh by this coordinator each time (plugin, access point, config path); the enablement state
    /// is read synchronously from assets and config, and stop requests are sent via the connection server.
    private lazy var process = DevicePluginProcessCoordinator(
        processHost: processHost,
        engineResolver: engineResolver,
        launchInputs: { [weak self] pluginID in
            await self?.makeLaunchInputs(pluginID)
        },
        isEnabled: { [weak self] pluginID in
            self?.assets.isEnabled(pluginID) ?? false
        },
        requestShutdown: { [weak self] pluginID in
            guard let self else { return false }
            return await self.linkServer.sendShutdown(to: pluginID)
        },
        configuration: DevicePluginProcessCoordinator.Configuration(
            restartBackoffSeconds: configuration.restartBackoffSeconds,
            shutdownGraceSeconds: configuration.shutdownGraceSeconds,
            stopTimeoutSeconds: configuration.stopTimeoutSeconds,
            crashLimit: configuration.crashLimit,
            readyTimeoutSeconds: configuration.readyTimeoutSeconds),
        logHandler: logHandler,
        hostNote: { [weak self] pluginID, text in
            Task { await self?.logBuffer.appendHostNote(pluginID, text) }
        },
        nap: nap)

    /// Process output buffer: consumes the output stream from process hosting; both the log read side and the change stream are served by it.
    private let logBuffer = DevicePluginLogBuffer()

    private var inventory = DevicePluginInventory()
    /// Full state published by process management: the process-side source for snapshot assembly.
    private var processStates: [String: DevicePluginProcessState] = [:]
    /// Sidebar badges reported by plugins via the page channel; cleared on uninstall and same-id replacement.
    private var badges: [String: String] = [:]
    /// Engine diagnosis from the recognition plugin's most recent key press (cleared on success), shown on plugin management and the settings page.
    private var speechEngineIssues: [String: DevicePluginEngineIssue] = [:]
    /// The recognition plugin's engine resolution result is cached once per host run per declaration: version probing has a timeout and cannot run on every key press.
    /// Only successes are cached: once the environment is fixed, the next key press takes effect.
    private var resolvedSpeechEngines: [DevicePluginEngineRequirement: String] = [:]
    private var runtime = RuntimeInfo()
    private var lastPublishedPhases: [String: DevicePluginProcessPhase] = [:]
    private var pagePostContinuations: [UUID: AsyncStream<DevicePluginPagePost>.Continuation] = [:]

    private var snapshotContinuations: [UUID: AsyncStream<DevicePluginSnapshot>.Continuation] = [:]
    private var protocolErrorContinuations: [UUID: AsyncStream<DevicePluginProtocolError>.Continuation] = [:]
    private var latestSnapshot: DevicePluginSnapshot?
    private var started = false
    private var stopped = false
    /// The connection server failed to start in this run: access points cannot be issued, all enabled plugins land in "launch
    /// failed", and enable and restart requests are rejected (plugin-process-lifecycle "exceptions and degradation").
    private var linkServerUnavailable = false
    /// Plugins being uninstalled or replaced: during install/uninstall their enable, disable and restart requests are all ignored —
    /// the process is parked awaiting release, and changing the enablement state now would let the old version revive first or the new version be released by mistake.
    private var removalInFlight: Set<String> = []
    private var ingestionTasks: [Task<Void, Never>] = []

    public init(
        manifestSource: any DevicePluginManifestSource,
        processHost: any DevicePluginProcessHostPort,
        linkServer: any DevicePluginLinkServerPort,
        configStore: any DevicePluginConfigStorePort,
        enablementStore: any DevicePluginEnablementStorePort,
        installer: any DevicePluginInstallerPort,
        engineResolver: any DevicePluginEngineResolverPort,
        configuration: Configuration = Configuration(),
        dataDirectory: (@Sendable (String) -> String?)? = nil,
        language: String? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in },
        nap: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.processHost = processHost
        self.linkServer = linkServer
        self.engineResolver = engineResolver
        self.assets = DevicePluginAssetCoordinator(
            manifestSource: manifestSource,
            installer: installer,
            configStore: configStore,
            enablementStore: enablementStore,
            logHandler: logHandler)
        self.configuration = configuration
        self.dataDirectory = dataDirectory
        self.language = language
        self.now = now
        self.logHandler = logHandler
        self.nap = nap
    }

    /// Creates a snapshot subscription stream with its own buffer; a new subscriber immediately receives the most recently published snapshot.
    public func makeSnapshotStream() -> AsyncStream<DevicePluginSnapshot> {
        let id = UUID()
        let initial = latestSnapshot
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(id) }
            }
            if let initial {
                continuation.yield(initial)
            }
        }
    }

    private func removeSnapshotContinuation(_ id: UUID) {
        snapshotContinuations.removeValue(forKey: id)
    }

    /// Plugin protocol errors (author-facing): the error floating window in developer mode subscribes to it; the same content is also written to the plugin output log.
    public func makeProtocolErrorStream() -> AsyncStream<DevicePluginProtocolError> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            protocolErrorContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeProtocolErrorContinuation(id) }
            }
        }
    }

    private func removeProtocolErrorContinuation(_ id: UUID) {
        protocolErrorContinuations.removeValue(forKey: id)
    }

    // MARK: - Plugin logs

    /// Log change notification stream: carries only a "changed" signal, and the subscriber pulls the full buffer after waking — the buffer
    /// is bounded, so pulling the full buffer has no gaps and avoids incremental reconciliation.
    public func makeLogChangeStream() async -> AsyncStream<Void> {
        await logBuffer.makeChangeStream()
    }

    public func pluginLogLines(for pluginID: String) async -> [DevicePluginLogLine] {
        await logBuffer.lines(pluginID)
    }

    /// Only clears the buffer and does not touch the process: output after clearing enters the buffer as usual.
    public func clearPluginLogLines(for pluginID: String) async {
        await logBuffer.clear(pluginID)
    }

    // MARK: - Startup

    /// Host startup: scan and materialize config → start the connection server → claim plugins by enablement state. The server
    /// is always started (including runs with zero plugins): runtime import is the normal install path, so the access point must be available at any time;
    /// it must be ready before claiming, since the first launch of an enabled plugin needs the access point.
    public func start() async {
        guard !started else { return }
        started = true
        await logBuffer.start(processHost.outputEvents)
        await assets.start()
        do {
            _ = try await linkServer.start()
        } catch {
            logHandler("plugin.server start failed error=\(error) — plugins cannot start for this run", .error)
            linkServerUnavailable = true
        }
        await process.activate()
        await consumeProcessStates()
        await consumeConnectionEvents()
        await consumePageEvents()
        await consumeInventory()
        publishSnapshot()
    }

    /// Host-exit linkage: stop processes first (wait for exit), then stop the server, and finally terminate the snapshot stream and log buffer.
    public func stop() async {
        guard started, !stopped else { return }
        stopped = true
        await process.stopAll()
        await linkServer.stop()
        processStates = await process.currentStates()
        publishSnapshot()
        for task in ingestionTasks {
            task.cancel()
        }
        ingestionTasks.removeAll()
        for continuation in snapshotContinuations.values {
            continuation.finish()
        }
        snapshotContinuations.removeAll()
        latestSnapshot = nil
        // The log buffer is cleared on host exit (in-memory semantics, not written to disk).
        await logBuffer.discardAll()
    }

    // MARK: - Enable, disable and restart

    /// Enable (main UI "Plugin Management" page): after the enablement state is written to disk, process management converges to it, launching if there is no process.
    /// Idempotent when already enabled. A write failure throws; neither the enablement state nor the process changes.
    public func enablePlugin(pluginID: String) async throws(DevicePluginEnablementStoreError) {
        guard !stopped, !removalInFlight.contains(pluginID),
              let plugin = await assets.plugin(pluginID) else { return }
        // A one-shot plugin has nothing to launch: enabling only records the state (a recognition plugin then appears in the recognition service dropdown).
        if plugin.manifest.kind.attributes.lifecycle == .oneShot {
            try await assets.setEnabled(pluginID, true)
            publishSnapshot()
            return
        }
        // The connection server did not start: launch is bound to fail, so the enable request stops here and the enablement state is unchanged.
        guard !linkServerUnavailable else {
            logHandler("plugin.enable rejected id=\(pluginID) reason=link server unavailable", .error)
            return
        }
        try await assets.setEnabled(pluginID, true)
        await process.reconcile(pluginID)
    }

    /// Disable: after the enablement state is written to disk, take the stop path; the process is not relaunched after exit, nor at the next host
    /// startup; config is kept. Returns without waiting for the process to exit. A write failure throws and the plugin keeps running.
    public func disablePlugin(pluginID: String) async throws(DevicePluginEnablementStoreError) {
        guard !stopped, !removalInFlight.contains(pluginID),
              await assets.plugin(pluginID) != nil else { return }
        try await assets.setEnabled(pluginID, false)
        // The badge was reported by this run: cleared on disable, and re-reported by the new process after re-enabling.
        badges.removeValue(forKey: pluginID)
        await process.reconcile(pluginID)
        // The recognition plugin is not in process management, so phase changes do not come back through the process state stream.
        publishSnapshot()
    }

    /// Manual restart entry (main UI "Plugin Management" page): restart immediately, without counting backoff. A disabled plugin has no
    /// process to restart and is left alone.
    public func restartPlugin(pluginID: String) async {
        guard !stopped, !removalInFlight.contains(pluginID),
              await assets.plugin(pluginID) != nil else { return }
        guard !linkServerUnavailable else {
            logHandler("plugin.restart rejected id=\(pluginID) reason=link server unavailable", .error)
            return
        }
        await process.restart(pluginID)
    }

    // MARK: - Asset package install/uninstall

    /// Import an asset package (zip or plugin folder): unpack/copy and validate → for the same id, first stop until the process exits →
    /// replace the directory → register. Engine and version satisfaction are not at the import gate (environment-dependent, diagnosed at startup). New installs
    /// are enabled by default and launched as soon as import succeeds; same-id replacement keeps the pre-replacement enablement state, and plugins enabled before replacement
    /// continue running immediately on the new version. When the same id is already installed, first confirm via `confirmReplace` (installed, to-be-imported);
    /// if the user declines, the installed version is kept and the draft is dropped (the staging area is wholly cleared at the next import).
    /// Returns the plugin id; nil when the user cancels the replacement.
    @discardableResult
    public func installPackage(
        archiveURL: URL,
        confirmReplace: (@Sendable (_ installed: DevicePluginManifest, _ incoming: DevicePluginManifest) async -> Bool)? = nil
    ) async throws(DevicePluginInstallError) -> String? {
        guard !stopped else {
            throw .installFailed("host is stopping")
        }
        let draft = try await assets.inspectPackage(archiveURL: archiveURL)
        let id = draft.manifest.id
        if let installed = await assets.plugin(id), let confirmReplace,
           !(await confirmReplace(installed.manifest, draft.manifest)) {
            logHandler("plugin.install cancelled id=\(id) — kept the installed version", .info)
            return nil
        }
        let replacing = await assets.plugin(id)?.directory
        if replacing != nil {
            removalInFlight.insert(id)
        }
        defer { removalInFlight.remove(id) }
        // Install/uninstall ordering: first stop the old process, then touch the disk.
        if replacing != nil {
            await process.halt(id)
        }
        do {
            try await assets.commitPackage(draft, replacing: replacing)
        } catch {
            logHandler("plugin.install commit failed id=\(id) error=\(error)", .error)
            // The old directory is rolled back: an enabled plugin is immediately brought back on the old version.
            await process.reconcile(id)
            throw error
        }
        // The badge was reported by the old version's process and is not carried over to the new version.
        badges.removeValue(forKey: id)
        speechEngineIssues.removeValue(forKey: id)
        if draft.manifest.kind.attributes.lifecycle == .oneShot {
            // A one-shot plugin is not handed to process management; if a same-id replacement replaced a long-running plugin, the old process was already stopped above.
            await process.forget(id)
            processStates.removeValue(forKey: id)
        } else {
            // Release after placement: a plugin enabled before replacement continues immediately on the new version; if the engine is not ready it lands in "launch failed" at this moment
            // with engineIssue attached, so an upgrade exposes environment problems right away instead of waiting for the user's next manual restart.
            await process.adopt(id)
            await process.reconcile(id)
        }
        publishSnapshot()
        logHandler(
            "plugin.installed id=\(id) version=\(draft.manifest.version) replaced=\(replacing != nil)",
            .info)
        return id
    }

    /// Uninstall: stop until the process exits → clear the process record and revoke the token → remove the registration, delete the install directory, managed
    /// config and enablement state record. A file deletion failure throws to the UI; the registration is already removed at that point, and a leftover directory
    /// reappears as a new plugin at the next host startup scan. Idempotent and silent for an unknown id.
    public func uninstallPlugin(pluginID: String) async throws(DevicePluginInstallError) {
        guard !stopped, await assets.plugin(pluginID) != nil else { return }
        removalInFlight.insert(pluginID)
        defer { removalInFlight.remove(pluginID) }
        // Install/uninstall ordering: first wait for the old process to exit, then touch the disk.
        await process.halt(pluginID)
        await process.forget(pluginID)
        processStates.removeValue(forKey: pluginID)
        badges.removeValue(forKey: pluginID)
        speechEngineIssues.removeValue(forKey: pluginID)
        // After uninstall the logs disappear with the plugin; a same-id reinstall does not pick up the previous installation's output. Replacement does not clear them:
        // it is the same plugin before and after the upgrade.
        await logBuffer.clear(pluginID)
        // Revocation disconnects the plugin's active connections: the on-screen display and microphone subscription are released on their respective connection-close paths.
        await linkServer.revoke(pluginID: pluginID)
        try await assets.uninstall(pluginID: pluginID)
        publishSnapshot()
        logHandler("plugin.uninstalled id=\(pluginID)", .info)
    }

    /// Export: the plugin's own assets are zipped to the path the user chose; managed config and secrets do not travel with the package
    /// (plugin-package-v1 "placement contract").
    public func exportPlugin(pluginID: String, to destinationURL: URL) async throws(DevicePluginInstallError) {
        try await assets.exportPlugin(pluginID: pluginID, to: destinationURL)
    }

    // MARK: - Process events

    private func makeLaunchInputs(_ pluginID: String) async -> DevicePluginProcessCoordinator.LaunchInputs? {
        guard !stopped, let plugin = await assets.plugin(pluginID) else { return nil }
        guard let endpoint = await linkServer.admit(pluginID: pluginID) else { return nil }
        let configFileURL = await assets.configFileURL(pluginID: pluginID)
        return DevicePluginProcessCoordinator.LaunchInputs(
            plugin: plugin,
            accessPoint: PluginLinkAccessPoint(
                webSocketURL: endpoint.webSocketURL,
                token: endpoint.token,
                configFileURL: configFileURL.path,
                language: language,
                dataDirectory: dataDirectory?(pluginID)))
    }

    /// Plugin install directory: images in the component tree resolve relative to it, and the on-screen display service fetches it via a closure from the composition root.
    public func pluginDirectory(_ pluginID: String) async -> URL? {
        await assets.plugin(pluginID)?.directory
    }

    /// Candidates for the KEY4 switching cycle: enabled plugins that can take over the device screen, sorted by display name.
    public func displayCandidates() -> [DisplayCandidate] {
        inventory.plugins
            .filter { assets.isEnabled($0.manifest.id) && $0.manifest.kind.attributes.showsOnDeviceScreen }
            .map { DisplayCandidate(pluginID: $0.manifest.id, displayName: $0.manifest.displayName) }
            .sorted {
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.pluginID < $1.pluginID : order == .orderedAscending
            }
    }

    private func consumeInventory() async {
        let stream = await assets.makeInventoryStream()
        ingestionTasks.append(Task { [weak self] in
            for await inventory in stream {
                await self?.applyInventory(inventory)
            }
        })
    }

    /// A manifest change claims the process record (idempotent): both the host-startup scan registration and runtime import go through here,
    /// and at claim time process management decides whether to launch based on the enablement state from assets and config. The claim happens before publishing and
    /// the process state is fetched synchronously, so the page never sees a frame of the manifest without a phase.
    private func applyInventory(_ inventory: DevicePluginInventory) async {
        self.inventory = inventory
        for plugin in inventory.plugins where plugin.manifest.kind.attributes.lifecycle == .longRunning {
            await process.adopt(plugin.manifest.id)
        }
        processStates = await process.currentStates()
        publishSnapshot()
    }

    private func consumeProcessStates() async {
        let stream = await process.makeStateStream()
        ingestionTasks.append(Task { [weak self] in
            for await states in stream {
                await self?.applyProcessStates(states)
            }
        })
    }

    private func applyProcessStates(_ states: [String: DevicePluginProcessState]) {
        processStates = states
        publishSnapshot()
    }

    private func consumeConnectionEvents() async {
        let stream = await linkServer.makeConnectionEventsStream()
        ingestionTasks.append(Task { [weak self] in
            for await event in stream {
                await self?.handleConnection(event)
            }
        })
    }

    /// Connection server events are only relayed to process management: the phase is derived there, and orchestration keeps no connection state.
    private func handleConnection(_ event: DevicePluginConnectionEvent) async {
        guard !stopped else { return }
        switch event {
        case .connected(let id):
            logHandler("plugin.connected id=\(id)", .info)
            await process.noteConnected(id)
        case .ready(let id):
            logHandler("plugin.ready id=\(id)", .info)
            await process.noteReady(id)
        case .rejected(let id):
            logHandler("plugin.handshake rejected id=\(id)", .warning)
        case .protocolError(let id, let detail):
            logHandler("plugin.protocol error id=\(id) detail=\(detail)", .warning)
            await logBuffer.appendHostNote(id, "[SlashVibe] protocol error: \(detail)")
            for continuation in protocolErrorContinuations.values {
                continuation.yield(DevicePluginProtocolError(pluginID: id, detail: detail))
            }
        case .closed(let id):
            logHandler("plugin.disconnected id=\(id)", .info)
            await process.noteDisconnected(id)
        case .heartbeatTimedOut(let id):
            logHandler("plugin.heartbeat timed out id=\(id) — killing the process", .warning)
            await process.noteHeartbeatTimedOut(id)
        }
    }

    // MARK: - In-App pages

    /// Creates a page message subscription stream (plugin → its own in-App page); filtering by plugin is done by the subscriber.
    public func makePagePostStream() -> AsyncStream<DevicePluginPagePost> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: DevicePluginPagePost.self, bufferingPolicy: .bufferingNewest(256))
        let id = UUID()
        pagePostContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removePagePostContinuation(id) }
        }
        return stream
    }

    private func removePagePostContinuation(_ id: UUID) {
        pagePostContinuations[id] = nil
    }

    /// Page → plugin. When the plugin is not connected the connection server drops it: the page re-requests data once the plugin connects.
    public func sendPageMessage(_ data: PluginValue, to pluginID: String) async {
        await linkServer.sendPageMessage(data, to: pluginID)
    }

    /// The App UI language changed: plugins launched afterwards are injected with the new value; plugins that declared pages receive
    /// `languageChanged` (old plugins that do not use pages do not recognize this message), and the connection server drops it for those not connected.
    public func setLanguage(_ language: String) async {
        guard language != self.language else { return }
        self.language = language
        // Recipients are fetched fresh: the manifest projection arrives via a stream and may not have arrived yet in the first moment after startup.
        let recipients = await assets.installedPlugins()
            .filter { $0.manifest.page != nil }
            .map(\.manifest.id)
        for pluginID in recipients.sorted() {
            await linkServer.sendLanguageChanged(language, to: pluginID)
        }
    }

    private func consumePageEvents() {
        let linkServer = self.linkServer
        ingestionTasks.append(Task { [weak self] in
            for await event in linkServer.pageEvents {
                await self?.handlePage(event)
            }
        })
    }

    private func handlePage(_ event: DevicePluginPageEvent) {
        guard !stopped else { return }
        switch event {
        case .pagePost(let pluginID, let data):
            guard inventory.plugins.contains(where: { $0.manifest.id == pluginID }) else { return }
            let post = DevicePluginPagePost(pluginID: pluginID, data: data)
            for continuation in pagePostContinuations.values {
                if case .dropped = continuation.yield(post) {
                    logHandler("plugin.page post dropped id=\(pluginID) reason=queue full", .warning)
                }
            }
        case .badge(let pluginID, let text):
            // After disabling, a badge may still arrive late before the process exits; it is not accepted.
            guard inventory.plugins.contains(where: { $0.manifest.id == pluginID }),
                  assets.isEnabled(pluginID),
                  badges[pluginID] != text else { return }
            badges[pluginID] = text
            publishSnapshot()
        }
    }

    // MARK: - Config

    /// Config form read model: declared items + current effective values bundled per plugin, ascending id.
    public func configInputs() async -> [DevicePluginConfigInput] {
        await assets.configInputs()
    }

    public func setConfigValue(
        pluginID: String,
        key: String,
        value: DevicePluginConfigValue
    ) async throws(DevicePluginConfigSaveError) {
        try await assets.setConfigValue(pluginID: pluginID, key: key, value: value)
    }

    // MARK: - Speech recognition plugin

    /// Write a line to the plugin log panel (failure diagnostics for each dictation by the recognition plugin).
    public func appendNote(pluginID: String, text: String) async {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            await logBuffer.appendHostNote(pluginID, String(line))
        }
    }

    // MARK: - Snapshot

    /// Runtime facts for plugin management (see `RuntimeInfo`).
    public func runtimeInfo() -> RuntimeInfo { runtime }

    /// Current process pid of each plugin: an outlet for process management's source of truth; the management page's resource sampling fetches it fresh on each tick
    /// (independent of the snapshot publishing moment, so it does not go through `RuntimeInfo`).
    public func currentPids() async -> [String: Int32] {
        await process.currentPids()
    }

    /// Derive the run start and crash-restart count from process management phase changes: consecutive running keeps the original start,
    /// entering restarting counts once; plugins not in the manifest disappear with this rebuild.
    private func updateRuntime() {
        let instant = now()
        var next = RuntimeInfo()
        for (id, state) in processStates {
            let previous = lastPublishedPhases[id]
            if state.phase == .running {
                next.runningSince[id] = previous == .running ? runtime.runningSince[id] ?? instant : instant
            }
            var restarts = runtime.crashRestarts[id] ?? 0
            if case .restarting = state.phase {
                if case .restarting? = previous {} else { restarts += 1 }
            }
            if restarts > 0 { next.crashRestarts[id] = restarts }
        }
        runtime = next
        lastPublishedPhases = processStates.mapValues(\.phase)
    }

    /// The snapshot is assembled from two places: the manifest and scan failures from the manifest, and the phase and engineIssue from process management.
    private func publishSnapshot() {
        updateRuntime()
        let plugins = inventory.plugins.map { plugin -> DevicePluginStatus in
            let id = plugin.manifest.id
            // A one-shot plugin has no process state: its phase is `.onDemand` when enabled.
            if plugin.manifest.kind.attributes.lifecycle == .oneShot {
                return DevicePluginStatus(
                    manifest: plugin.manifest,
                    process: assets.isEnabled(id) ? .onDemand : .disabled,
                    engineIssue: speechEngineIssues[id],
                    directory: plugin.directory)
            }
            let state = processStates[id] ?? DevicePluginProcessState(phase: .disabled)
            return DevicePluginStatus(
                manifest: plugin.manifest,
                process: state.phase,
                engineIssue: state.engineIssue,
                failure: state.failure,
                badge: badges[id],
                directory: plugin.directory)
        }
        let snapshot = DevicePluginSnapshot(
            plugins: plugins,
            scanFailures: inventory.scanFailures,
            enablementLoadFailed: inventory.enablementLoadFailed)
        latestSnapshot = snapshot
        for continuation in snapshotContinuations.values {
            continuation.yield(snapshot)
        }
    }
}

extension DevicePluginCoordinator: SpeechPluginLaunchSource {
    /// Launch parameters of the recognition plugin: entry or engine command, an environment from the same source as device plugins (config file, data directory,
    /// login PATH, UI language), plus reserved config items.
    public func launch(pluginID: String) async throws(SpeechPluginLaunchError) -> SpeechPluginLaunch {
        guard !stopped, let plugin = await assets.plugin(pluginID) else { throw .notInstalled }
        guard plugin.manifest.kind == .speechRecognition else { throw .notSpeechPlugin }
        guard assets.isEnabled(pluginID) else { throw .disabled }
        guard let values = await assets.readableConfigValues(pluginID: pluginID) else { throw .configUnreadable }

        var enginePath: String?
        if let requirement = plugin.manifest.engine {
            if let cached = resolvedSpeechEngines[requirement] {
                enginePath = cached
            } else {
                switch await engineResolver.resolve(requirement) {
                case .failed(let issue):
                    logHandler("plugin.speech engine unresolved id=\(pluginID) issue=\(issue)", .warning)
                    speechEngineIssues[pluginID] = issue
                    publishSnapshot()
                    throw .engineNotReady(issue)
                case .resolved(let path):
                    resolvedSpeechEngines[requirement] = path
                    enginePath = path
                }
            }
        }
        if speechEngineIssues.removeValue(forKey: pluginID) != nil {
            publishSnapshot()
        }

        var environment = PluginLinkAccessPoint.hostEnvironment(
            configFileURL: await assets.configFileURL(pluginID: pluginID).path,
            language: language,
            dataDirectory: dataDirectory?(pluginID))
        environment["PATH"] = await engineResolver.pathEnvironment()
        if case .string(let key)? = values[SpeechPluginConfigKey.apiKey], !key.isEmpty {
            environment["SLASHVIBE_API_KEY"] = key
        }
        return SpeechPluginLaunch(
            command: DevicePluginLaunchCommand(plugin: plugin, enginePath: enginePath, absoluteEntry: true),
            environment: environment,
            model: Self.nonEmptyString(values[SpeechPluginConfigKey.model]),
            endpoint: Self.nonEmptyString(values[SpeechPluginConfigKey.endpoint]))
    }

    private static func nonEmptyString(_ value: DevicePluginConfigValue?) -> String? {
        guard case .string(let raw)? = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
