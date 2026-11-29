import Foundation
import SlashVibeApplication
import SlashVibeDomain

// MARK: - Test doubles for assets and config

actor StubDevicePluginManifestSource: DevicePluginManifestSource {
    private var outcomes: [DevicePluginScanOutcome] = []

    func setOutcomes(_ outcomes: [DevicePluginScanOutcome]) {
        self.outcomes = outcomes
    }

    func manifests() async -> [DevicePluginScanOutcome] {
        outcomes
    }
}

actor StubDevicePluginConfigStore: DevicePluginConfigStorePort {
    private(set) var saved: [(pluginID: String, values: [String: DevicePluginConfigValue])] = []
    private var stored: [String: [String: DevicePluginConfigValue]] = [:]
    private var loadError: DevicePluginConfigStoreError?

    func setStored(_ values: [String: DevicePluginConfigValue], pluginID: String) {
        stored[pluginID] = values
    }

    /// Once set, load always throws this error, simulating the hosted file being unreadable.
    func setLoadError(_ error: DevicePluginConfigStoreError?) {
        loadError = error
    }

    func lastSavedValues(pluginID: String) -> [String: DevicePluginConfigValue]? {
        saved.last(where: { $0.pluginID == pluginID })?.values
    }

    func load(pluginID: String) throws(DevicePluginConfigStoreError) -> [String: DevicePluginConfigValue]? {
        if let loadError {
            throw loadError
        }
        return stored[pluginID]
    }

    func save(pluginID: String, values: [String: DevicePluginConfigValue]) throws(DevicePluginConfigStoreError) {
        saved.append((pluginID, values))
        stored[pluginID] = values
    }

    nonisolated func fileURL(pluginID: String) -> URL {
        URL(fileURLWithPath: "/tmp/sv-stub-plugin-configs/\(pluginID).json")
    }
}

actor StubDevicePluginInstaller: DevicePluginInstallerPort {
    /// The manifest returned when inspect succeeds.
    var draftManifest: DevicePluginManifest?
    private(set) var commits: [(pluginID: String, replacing: Bool)] = []
    private(set) var uninstalls: [(pluginID: String, directory: URL)] = []
    var commitError: DevicePluginInstallError?

    func setDraft(
        id: String,
        version: String,
        engine: DevicePluginEngineRequirement? = nil,
        config: [DevicePluginConfigField] = []
    ) throws {
        draftManifest = try DevicePluginManifest(
            id: id, displayName: id, entry: "run.sh", config: config, version: version, engine: engine)
    }

    func setCommitError(_ error: DevicePluginInstallError?) {
        commitError = error
    }

    func inspect(archiveURL: URL) throws(DevicePluginInstallError) -> DevicePluginPackageDraft {
        guard let draftManifest else {
            throw .installFailed("stub has no draft configured")
        }
        return DevicePluginPackageDraft(
            manifest: draftManifest,
            stagingDirectory: URL(fileURLWithPath: "/tmp/sv-stub-staging/\(draftManifest.id)"))
    }

    func commit(
        _ draft: DevicePluginPackageDraft,
        replacing existingDirectory: URL?
    ) throws(DevicePluginInstallError) -> DiscoveredDevicePlugin {
        if let commitError {
            throw commitError
        }
        commits.append((draft.manifest.id, existingDirectory != nil))
        return DiscoveredDevicePlugin(
            manifest: draft.manifest,
            directory: URL(fileURLWithPath: "/tmp/sv-stub-plugins/\(draft.manifest.id)"))
    }

    func uninstall(directory: URL, pluginID: String) throws(DevicePluginInstallError) {
        uninstalls.append((pluginID, directory))
    }

    private(set) var archives: [(directory: URL, destination: URL)] = []

    func archive(pluginDirectory: URL, to destinationURL: URL) throws(DevicePluginInstallError) {
        archives.append((pluginDirectory, destinationURL))
    }
}

actor StubDevicePluginEnablementStore: DevicePluginEnablementStorePort {
    private var stored: Set<String> = []
    private var loadError: DevicePluginEnablementStoreError?
    private var saveError: DevicePluginEnablementStoreError?
    private(set) var saves: [Set<String>] = []

    func setDisabled(_ pluginIDs: Set<String>) {
        stored = pluginIDs
    }

    /// Once set, load always throws this error, simulating the enablement state file being unreadable.
    func setLoadError(_ error: DevicePluginEnablementStoreError?) {
        loadError = error
    }

    func setSaveError(_ error: DevicePluginEnablementStoreError?) {
        saveError = error
    }

    func loadDisabledPluginIDs() throws(DevicePluginEnablementStoreError) -> Set<String> {
        if let loadError {
            throw loadError
        }
        return stored
    }

    func saveDisabledPluginIDs(_ pluginIDs: Set<String>) throws(DevicePluginEnablementStoreError) {
        if let saveError {
            throw saveError
        }
        saves.append(pluginIDs)
        stored = pluginIDs
    }
}

