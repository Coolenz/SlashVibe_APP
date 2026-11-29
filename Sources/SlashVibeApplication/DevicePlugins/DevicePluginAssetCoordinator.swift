import Foundation
import SlashVibeDomain

/// External projection of the installed manifest: plugins in the manifest (ascending id), directories that failed scanning, and whether
/// the enablement state file could be read.
public struct DevicePluginInventory: Sendable, Equatable {
    public var plugins: [DiscoveredDevicePlugin]
    public var scanFailures: [DevicePluginScanFailure]
    /// The enablement state file cannot be read: for this host run all plugins are treated as disabled and none is auto-launched
    /// (plugin-package-v1 "enablement state").
    public var enablementLoadFailed: Bool

    public init(
        plugins: [DiscoveredDevicePlugin] = [],
        scanFailures: [DevicePluginScanFailure] = [],
        enablementLoadFailed: Bool = false
    ) {
        self.plugins = plugins
        self.scanFailures = scanFailures
        self.enablementLoadFailed = enablementLoadFailed
    }
}

/// Assets and config: install directory, asset packages, config files and enablement state (plugin-package-v1). The source of truth is
/// the installed manifest, scan failures, effective config values and enablement state; processes and connections are not owned here. The install directory
/// is scanned only once at host startup; runtime registration and deregistration come only from import and uninstall (ADR 0007 decision 12).
/// The runtime source of truth for effective config values also lives here (the on-disk truth is in configStore): each field change
/// writes the whole table to disk once; effect semantics belong to the running plugin, which decides whether to read once at startup or watch the file
/// (plugin-link-v1 "config injection and effect").
/// The runtime source of truth for enablement state also lives here (the on-disk truth is in enablementStore): only disabled
/// plugins are recorded; new installs are enabled by default and write nothing. There is only this one copy in memory; orchestration and process management read it
/// synchronously via isEnabled and keep no copies of their own.
public actor DevicePluginAssetCoordinator {
    private let manifestSource: any DevicePluginManifestSource
    private let installer: any DevicePluginInstallerPort
    private let configStore: any DevicePluginConfigStorePort
    private let enablementStore: any DevicePluginEnablementStorePort
    private let logHandler: @Sendable (String, LogLevel) -> Void

    private var discoveredByPlugin: [String: DiscoveredDevicePlugin] = [:]
    private var scanFailures: [DevicePluginScanFailure] = []
    /// Runtime source of truth for effective config values (defaults already merged); the on-disk truth is in configStore.
    private var configValuesByPlugin: [String: [String: DevicePluginConfigValue]] = [:]
    /// Plugins whose managed config file cannot be read: the form is presented with defaults and annotated; the original file is kept untouched.
    private var unreadableConfigPlugins: Set<String> = []
    private let enablement = DevicePluginEnablementState()
    private var enablementLoadFailed = false
    private var inventoryContinuations: [UUID: AsyncStream<DevicePluginInventory>.Continuation] = [:]
    private var started = false

    public init(
        manifestSource: any DevicePluginManifestSource,
        installer: any DevicePluginInstallerPort,
        configStore: any DevicePluginConfigStorePort,
        enablementStore: any DevicePluginEnablementStorePort,
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.manifestSource = manifestSource
        self.installer = installer
        self.configStore = configStore
        self.enablementStore = enablementStore
        self.logHandler = logHandler
    }

    /// Creates a manifest subscription stream with its own buffer; a new subscriber immediately receives the current manifest.
    public func makeInventoryStream() -> AsyncStream<DevicePluginInventory> {
        let id = UUID()
        let initial = inventory()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            inventoryContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeInventoryContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    private func removeInventoryContinuation(_ id: UUID) {
        inventoryContinuations.removeValue(forKey: id)
    }

    private func inventory() -> DevicePluginInventory {
        DevicePluginInventory(
            plugins: discoveredByPlugin.values.sorted { $0.manifest.id < $1.manifest.id },
            scanFailures: scanFailures,
            enablementLoadFailed: enablementLoadFailed)
    }

    private func publish() {
        let inventory = inventory()
        for continuation in inventoryContinuations.values {
            continuation.yield(inventory)
        }
    }

    // MARK: - Scanning

    /// Startup scan (once only at host startup, when the registry is empty): bad directories go to the failure surface, new directories
    /// are registered and have their config materialized, then the enablement state is read in.
    public func start() async {
        guard !started else { return }
        started = true
        var failures: [DevicePluginScanFailure] = []
        var diskByID: [String: DiscoveredDevicePlugin] = [:]
        for outcome in await manifestSource.manifests() {
            switch outcome {
            case .failed(let directoryName, let error):
                failures.append(DevicePluginScanFailure(
                    directoryName: directoryName, reason: String(describing: error)))
                logHandler("plugin.scan failed directory=\(directoryName) error=\(error)", .warning)
            case .loaded(let plugin):
                // The manifest id is the sole identity: for duplicate ids only the first directory is kept; the later ones are recorded as conflicts.
                if diskByID[plugin.manifest.id] != nil {
                    failures.append(DevicePluginScanFailure(
                        directoryName: plugin.directory.lastPathComponent,
                        reason: "duplicate manifest id \(plugin.manifest.id)"))
                    logHandler("plugin.scan duplicate id=\(plugin.manifest.id) directory=\(plugin.directory.lastPathComponent) skipped", .warning)
                } else {
                    diskByID[plugin.manifest.id] = plugin
                }
            }
        }
        scanFailures = failures
        for (_, plugin) in diskByID {
            discoveredByPlugin[plugin.manifest.id] = plugin
            // Materialization is done uniformly during the scan, not at launch: manifest upgrade convergence completes at scan time,
            // so the form read model (configInputs) never needs to touch the disk again.
            await materializeConfig(for: plugin)
        }
        do {
            enablement.replace(with: try await enablementStore.loadDisabledPluginIDs())
        } catch {
            // The original file is kept untouched. The enablement state is unknown, so for this run all plugins are treated as disabled: do not let
            // plugins the user had disabled auto-run; it is rewritten the next time the user enables or disables.
            logHandler("plugin.enablement load failed error=\(error) — no plugin starts automatically in this run", .error)
            enablementLoadFailed = true
            enablement.replace(with: Set(diskByID.keys))
        }
        publish()
    }

    // MARK: - Manifest

    public func installedPlugins() -> [DiscoveredDevicePlugin] {
        discoveredByPlugin.values.sorted { $0.manifest.id < $1.manifest.id }
    }

    public func plugin(_ pluginID: String) -> DiscoveredDevicePlugin? {
        discoveredByPlugin[pluginID]
    }

    // MARK: - Enablement state

    /// Enabled unless on the disabled list; new installs (import or paste) do not enter the list. Synchronous read: process management uses it
    /// in the synchronous section of transitions and phase derivation.
    nonisolated public func isEnabled(_ pluginID: String) -> Bool {
        !enablement.isDisabled(pluginID)
    }

    /// Write to disk first, then update memory: if the write fails the enablement state is unchanged and the caller reports the error to the user.
    public func setEnabled(_ pluginID: String, _ enabled: Bool) async throws(DevicePluginEnablementStoreError) {
        var next = enablement.disabled
        if enabled {
            next.remove(pluginID)
        } else {
            next.insert(pluginID)
        }
        try await enablementStore.saveDisabledPluginIDs(next)
        enablement.replace(with: next)
        enablementLoadFailed = false
        logHandler("plugin.enablement saved id=\(pluginID) enabled=\(enabled)", .info)
        // The read-failure marker is delivered with the manifest: after a successful rewrite the error on the page must be withdrawn.
        publish()
    }

    // MARK: - Install and uninstall

    public func inspectPackage(archiveURL: URL) async throws(DevicePluginInstallError) -> DevicePluginPackageDraft {
        try await installer.inspect(archiveURL: archiveURL)
    }

    /// The asset package lands in the install directory and is registered: for same-id replacement the managed config is kept; materializeConfig
    /// converges the stored values to the new manifest, which is the config continuity of the upgrade path.
    @discardableResult
    public func commitPackage(
        _ draft: DevicePluginPackageDraft,
        replacing existingDirectory: URL?
    ) async throws(DevicePluginInstallError) -> DiscoveredDevicePlugin {
        let plugin = try await installer.commit(draft, replacing: existingDirectory)
        discoveredByPlugin[plugin.manifest.id] = plugin
        await materializeConfig(for: plugin)
        publish()
        return plugin
    }

    /// Uninstall: first remove the registration (the UI reflects it immediately), then delete the install directory, managed config and enablement state record;
    /// a delete failure throws to the UI, and a leftover directory reappears as a new plugin at the next host startup scan.
    public func uninstall(pluginID: String) async throws(DevicePluginInstallError) {
        guard let plugin = discoveredByPlugin[pluginID] else { return }
        dropRegistration(pluginID)
        do {
            try await installer.uninstall(directory: plugin.directory, pluginID: pluginID)
        } catch {
            logHandler("plugin.uninstall failed id=\(pluginID) error=\(error)", .error)
            throw error
        }
        await forgetEnablement(pluginID: pluginID)
        publish()
    }

    /// Uninstall removes the id from the disabled list: reinstalling the same id is treated as a new install, enabled by default. A write failure does not block
    /// uninstall; a record left in the file only makes a reinstalled plugin appear disabled, which the user can fix by enabling it on the plugins page.
    private func forgetEnablement(pluginID: String) async {
        guard enablement.disabled.contains(pluginID) else { return }
        var next = enablement.disabled
        next.remove(pluginID)
        do {
            try await enablementStore.saveDisabledPluginIDs(next)
        } catch {
            logHandler("plugin.enablement forget failed id=\(pluginID) error=\(error)", .error)
            return
        }
        enablement.replace(with: next)
    }

    /// Only remove the registration (the process record is cleaned up by orchestration after stop returns).
    public func dropRegistration(_ pluginID: String) {
        discoveredByPlugin.removeValue(forKey: pluginID)
        configValuesByPlugin.removeValue(forKey: pluginID)
        unreadableConfigPlugins.remove(pluginID)
        publish()
    }

    /// Export: the plugin's own assets are zipped to the path the user chose; managed config and secrets do not travel with the package
    /// (plugin-package-v1 "placement contract").
    public func exportPlugin(pluginID: String, to destinationURL: URL) async throws(DevicePluginInstallError) {
        guard let plugin = discoveredByPlugin[pluginID] else {
            throw .installFailed("unknown plugin \(pluginID)")
        }
        try await installer.archive(pluginDirectory: plugin.directory, to: destinationURL)
    }

    // MARK: - Config

    /// First-launch materialization: when the managed file is missing or stored values do not match the manifest, rewrite with effective values
    /// (defaults already merged), ensuring the file the injection path points to always covers every declared item (ADR 0007 decision 4).
    /// A file that cannot be read is kept as is: it also holds secrets, and overwriting with defaults would silently lose data;
    /// the form is then presented with defaults and annotated as a read failure, and the file is rewritten only after the next write.
    private func materializeConfig(for plugin: DiscoveredDevicePlugin) async {
        let id = plugin.manifest.id
        let stored: [String: DevicePluginConfigValue]
        do {
            stored = try await configStore.load(pluginID: id) ?? [:]
        } catch {
            logHandler("plugin.config load failed id=\(id) error=\(error)", .error)
            unreadableConfigPlugins.insert(id)
            configValuesByPlugin[id] = Self.effectiveValues(fields: plugin.manifest.config, stored: [:])
            return
        }
        unreadableConfigPlugins.remove(id)
        let effective = Self.effectiveValues(fields: plugin.manifest.config, stored: stored)
        configValuesByPlugin[id] = effective
        do {
            try await configStore.save(pluginID: id, values: effective)
        } catch {
            // A materialization failure is a degraded path, not a blocker: the process launches as usual, and the plugin copes with an old file or a read failure itself.
            logHandler("plugin.config materialize failed id=\(id) error=\(error)", .error)
        }
    }

    /// Convergence of managed stored values to what the manifest declares: undeclared or type-mismatched values (leftovers after a manifest
    /// upgrade) are rebuilt from defaults, declared stored values are kept; a default change is not applied retroactively to values already written.
    static func effectiveValues(
        fields: [DevicePluginConfigField],
        stored: [String: DevicePluginConfigValue]
    ) -> [String: DevicePluginConfigValue] {
        var values: [String: DevicePluginConfigValue] = [:]
        for field in fields {
            if let value = stored[field.key], field.accepts(value) {
                values[field.key] = value
            } else {
                values[field.key] = field.resolvedDefaultValue
            }
        }
        return values
    }

    /// Injection path of the config file (used when synthesizing the access point at launch).
    public func configFileURL(pluginID: String) -> URL {
        configStore.fileURL(pluginID: pluginID)
    }

    /// Current effective values; nil when the managed file cannot be read: it also holds secrets, so defaults must not stand in (the recognition plugin
    /// refuses to launch on this basis and does not send an empty key).
    public func readableConfigValues(pluginID: String) -> [String: DevicePluginConfigValue]? {
        guard let plugin = discoveredByPlugin[pluginID], !unreadableConfigPlugins.contains(pluginID) else { return nil }
        return configValuesByPlugin[pluginID] ?? Self.effectiveValues(fields: plugin.manifest.config, stored: [:])
    }

    /// Config form read model: declared items + current effective values bundled per plugin, ascending id.
    public func configInputs() -> [DevicePluginConfigInput] {
        discoveredByPlugin.values
            .sorted { $0.manifest.id < $1.manifest.id }
            .map { plugin in
                DevicePluginConfigInput(
                    pluginID: plugin.manifest.id,
                    displayName: plugin.manifest.displayName,
                    fields: plugin.manifest.config,
                    values: configValuesByPlugin[plugin.manifest.id]
                        ?? Self.effectiveValues(fields: plugin.manifest.config, stored: [:]),
                    configLoadFailed: unreadableConfigPlugins.contains(plugin.manifest.id),
                    version: plugin.manifest.version,
                    author: plugin.manifest.author,
                    pluginDescription: plugin.manifest.pluginDescription)
            }
    }

    /// Single-field write: validate the key and value, merge into the current effective values, and atomically write the whole table to disk via configStore.
    /// Effect semantics belong to the running plugin: it decides whether to read once at startup or watch the file (plugin-link-v1
    /// "config injection and effect"). Logs carry only the plugin id and key, never the value. An unreadable
    /// original file is rewritten by this, and the read-failure marker is cleared with it.
    public func setConfigValue(
        pluginID: String,
        key: String,
        value: DevicePluginConfigValue
    ) async throws(DevicePluginConfigSaveError) {
        guard let plugin = discoveredByPlugin[pluginID] else {
            throw .unknownPlugin
        }
        guard let field = plugin.manifest.config.first(where: { $0.key == key }) else {
            throw .invalidField(key: key, reason: "not declared in manifest")
        }
        guard field.accepts(value) else {
            throw .invalidField(key: key, reason: "value does not match the field kind")
        }
        var value = value
        if plugin.manifest.kind == .speechRecognition, key == SpeechPluginConfigKey.apiKey, case .string(let raw) = value {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty || SpeechAPIKeyFormat.isWellFormed(trimmed) else {
                throw .invalidField(key: key, reason: "API key contains characters outside visible ASCII")
            }
            value = .string(trimmed)
        }
        var merged = configValuesByPlugin[pluginID]
            ?? Self.effectiveValues(fields: plugin.manifest.config, stored: [:])
        merged[key] = value
        do {
            try await configStore.save(pluginID: pluginID, values: merged)
        } catch {
            throw .store(error)
        }
        configValuesByPlugin[pluginID] = merged
        unreadableConfigPlugins.remove(pluginID)
        logHandler("plugin.config saved id=\(pluginID) key=\(key)", .info)
    }
}
