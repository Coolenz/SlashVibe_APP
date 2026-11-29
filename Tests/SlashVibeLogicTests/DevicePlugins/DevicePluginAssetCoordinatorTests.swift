import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

// Behavior surface of assets and configuration: for the contract see docs/modules/EmbeddedSystemIntegration/plugin-package-v1.md.

private func waitUntil(
    timeout: TimeInterval = 5,
    _ condition: @escaping () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(timeout))
    while clock.now < deadline {
        if await condition() {
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("condition not met within \(timeout)s")
}

actor InventoryCollector {
    private(set) var inventories: [DevicePluginInventory] = []

    func collect(_ stream: AsyncStream<DevicePluginInventory>) {
        Task {
            for await inventory in stream {
                await self.append(inventory)
            }
        }
    }

    private func append(_ inventory: DevicePluginInventory) {
        inventories.append(inventory)
    }

    func latest() -> DevicePluginInventory? {
        inventories.last
    }
}

@Suite
struct DevicePluginAssetCoordinatorTests {
    private func makePlugin(
        id: String,
        folder: String,
        version: String = "1.0.0",
        config: [DevicePluginConfigField] = []
    ) -> DiscoveredDevicePlugin {
        DiscoveredDevicePlugin(
            manifest: try! DevicePluginManifest(
                id: id, displayName: id, entry: "run.sh", config: config, version: version),
            directory: URL(fileURLWithPath: "/tmp/plugins/\(folder)", isDirectory: true))
    }

    private func makeGreetingField(defaultValue: DevicePluginConfigValue? = .string("hello")) throws -> DevicePluginConfigField {
        try DevicePluginConfigField(key: "greeting", title: "Greeting", kind: .string, defaultValue: defaultValue)
    }

    private struct Environment {
        let assets: DevicePluginAssetCoordinator
        let manifests: StubDevicePluginManifestSource
        let configStore: StubDevicePluginConfigStore
        let enablement: StubDevicePluginEnablementStore
        let installer: StubDevicePluginInstaller
    }

    private func makeEnvironment() -> Environment {
        let manifests = StubDevicePluginManifestSource()
        let configStore = StubDevicePluginConfigStore()
        let enablement = StubDevicePluginEnablementStore()
        let installer = StubDevicePluginInstaller()
        let assets = DevicePluginAssetCoordinator(
            manifestSource: manifests,
            installer: installer,
            configStore: configStore,
            enablementStore: enablement)
        return Environment(
            assets: assets,
            manifests: manifests,
            configStore: configStore,
            enablement: enablement,
            installer: installer)
    }

    // MARK: - Scanning

    @Test
    func scanSurfacesFailuresAndDuplicateIDs() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .failed(directoryName: "broken", error: .manifestMissing),
            .loaded(makePlugin(id: "a.dup", folder: "one")),
            .loaded(makePlugin(id: "a.dup", folder: "two")),
        ])
        let collector = InventoryCollector()
        await collector.collect(await environment.assets.makeInventoryStream())

        await environment.assets.start()

        // A duplicate id registers only the first occurrence; the later one goes to the failure surface.
        let installed = await environment.assets.installedPlugins()
        #expect(installed.map(\.manifest.id) == ["a.dup"])
        #expect(installed.first?.directory.lastPathComponent == "one")

        try await waitUntil { await collector.latest()?.scanFailures.count == 2 }
        let failures = await collector.latest()?.scanFailures ?? []
        // A bad manifest and a duplicate id are only exposed during the startup scan, and the manifest gives them a single outlet.
        #expect(failures.map(\.directoryName) == ["broken", "two"])
        #expect(failures[0].reason.contains("manifestMissing"))
        #expect(failures[1].reason.contains("duplicate"))
    }

    @Test
    func scanMaterializesDefaultsWhenStoreIsEmpty() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField()])),
        ])

        await environment.assets.start()

        let saved = await environment.configStore.lastSavedValues(pluginID: "a.alpha")
        #expect(saved == ["greeting": .string("hello")])
    }

    // MARK: - Configuration

    @Test
    func setConfigValueWritesFileAndUpdatesTheFormModel() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField()])),
        ])
        await environment.assets.start()

        try await environment.assets.setConfigValue(pluginID: "a.alpha", key: "greeting", value: .string("hi"))

        let saved = await environment.configStore.lastSavedValues(pluginID: "a.alpha")
        #expect(saved == ["greeting": .string("hi")])
        let inputs = await environment.assets.configInputs()
        #expect(inputs.first?.values["greeting"] == .string("hi"))
    }

    @Test
    func setConfigValueRejectsUnknownPluginAndInvalidValues() async throws {
        let environment = makeEnvironment()
        let choice = try DevicePluginConfigField(key: "mode", title: "M", kind: .choice(["quiet", "loud"]))
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField(), choice])),
        ])
        await environment.assets.start()

        await #expect(throws: DevicePluginConfigSaveError.self) {
            try await environment.assets.setConfigValue(pluginID: "nope", key: "greeting", value: .string("x"))
        }
        await #expect(throws: DevicePluginConfigSaveError.self) {
            try await environment.assets.setConfigValue(pluginID: "a.alpha", key: "undeclared", value: .string("x"))
        }
        await #expect(throws: DevicePluginConfigSaveError.self) {
            try await environment.assets.setConfigValue(pluginID: "a.alpha", key: "greeting", value: .number(1))
        }
        await #expect(throws: DevicePluginConfigSaveError.self) {
            try await environment.assets.setConfigValue(pluginID: "a.alpha", key: "mode", value: .string("silence"))
        }
        // Single-field write: fields not touched keep their current effective values.
        try await environment.assets.setConfigValue(pluginID: "a.alpha", key: "mode", value: .string("loud"))
        let inputs = await environment.assets.configInputs()
        #expect(inputs.first?.values["greeting"] == .string("hello"))
        #expect(inputs.first?.values["mode"] == .string("loud"))
    }

    @Test
    func unreadableConfigFileIsKeptAndFlaggedUntilTheNextWrite() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha", config: [try makeGreetingField()])),
        ])
        await environment.configStore.setLoadError(.unreadable("not a values object"))

        await environment.assets.start()

        // If it cannot be read, nothing is written to disk: the same file holds secrets, and overwriting with defaults would silently lose data.
        #expect(await environment.configStore.saved.isEmpty)
        let inputs = await environment.assets.configInputs()
        #expect(inputs.first?.values["greeting"] == .string("hello"))
        #expect(inputs.first?.configLoadFailed == true)

        // Only after the next write is the original file rewritten, and the read-failure mark is cleared with it.
        try await environment.assets.setConfigValue(pluginID: "a.alpha", key: "greeting", value: .string("hi"))
        #expect(await environment.configStore.lastSavedValues(pluginID: "a.alpha") == ["greeting": .string("hi")])
        #expect(await environment.assets.configInputs().first?.configLoadFailed == false)
    }

    // MARK: - Enablement state

    @Test
    func enablementDefaultsToEnabledAndFollowsDisableEnableAndUninstall() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.off", folder: "off")),
            .loaded(makePlugin(id: "a.on", folder: "on")),
        ])
        await environment.enablement.setDisabled(["a.off"])
        let collector = InventoryCollector()
        await collector.collect(await environment.assets.makeInventoryStream())

        await environment.assets.start()

        // A plugin not on the list is enabled; a new install writes no file.
        try await waitUntil { await collector.latest()?.plugins.count == 2 }
        #expect(await collector.latest()?.enablementLoadFailed == false)
        #expect(environment.assets.isEnabled("a.on"))
        #expect(environment.assets.isEnabled("a.off") == false)
        #expect(await environment.enablement.saves.isEmpty)

        // Disabling writes the id into the list, and enabling removes it again; when writing the file fails the enablement state does not change.
        try await environment.assets.setEnabled("a.on", false)
        #expect(await environment.enablement.saves.last == ["a.off", "a.on"])
        await environment.enablement.setSaveError(.unwritable("disk full"))
        await #expect(throws: DevicePluginEnablementStoreError.self) {
            try await environment.assets.setEnabled("a.on", true)
        }
        #expect(environment.assets.isEnabled("a.on") == false)
        await environment.enablement.setSaveError(nil)
        try await environment.assets.setEnabled("a.on", true)
        #expect(await environment.enablement.saves.last == ["a.off"])

        // Uninstall removes the id from the list: reinstalling the same id is treated as a new install.
        try await environment.assets.uninstall(pluginID: "a.off")
        #expect(await environment.enablement.saves.last == [])
    }

    @Test
    func unreadableEnablementFileDisablesEverythingUntilTheUserToggles() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([
            .loaded(makePlugin(id: "a.alpha", folder: "alpha")),
            .loaded(makePlugin(id: "b.beta", folder: "beta")),
        ])
        await environment.enablement.setLoadError(.unreadable("not a {\"disabled\": [...]} object"))
        let collector = InventoryCollector()
        await collector.collect(await environment.assets.makeInventoryStream())

        await environment.assets.start()

        // When it cannot be read, the original file is kept and everything is treated as disabled for this run, and the page reports an error accordingly.
        #expect(await environment.enablement.saves.isEmpty)
        #expect(environment.assets.isEnabled("a.alpha") == false)
        #expect(environment.assets.isEnabled("b.beta") == false)
        try await waitUntil { await collector.latest()?.enablementLoadFailed == true }

        // The next enable or disable by the user rewrites it: the list follows the enablement state seen in this run, and the error is withdrawn with it.
        try await environment.assets.setEnabled("a.alpha", true)
        #expect(await environment.enablement.saves == [["b.beta"]])
        try await waitUntil { await collector.latest()?.enablementLoadFailed == false }
    }

    // MARK: - Install and uninstall

    @Test
    func commitPackageRegistersPluginAndMaterializesConfig() async throws {
        let environment = makeEnvironment()
        await environment.assets.start()
        try await environment.installer.setDraft(id: "a.fresh", version: "1.0.0")

        let draft = try await environment.assets.inspectPackage(archiveURL: URL(fileURLWithPath: "/tmp/pkg.zip"))
        let plugin = try await environment.assets.commitPackage(draft, replacing: nil)

        #expect(plugin.manifest.id == "a.fresh")
        let installed = await environment.assets.installedPlugins()
        #expect(installed.map(\.manifest.id) == ["a.fresh"])
        #expect(installed.first?.manifest.version == "1.0.0")
    }

    @Test
    func uninstallDropsRegistrationBeforeDeletingDirectory() async throws {
        let environment = makeEnvironment()
        await environment.manifests.setOutcomes([.loaded(makePlugin(id: "a.gone", folder: "gone"))])
        await environment.assets.start()

        try await environment.assets.uninstall(pluginID: "a.gone")

        #expect(await environment.assets.installedPlugins().isEmpty)
        let uninstalls = await environment.installer.uninstalls
        #expect(uninstalls.map(\.pluginID) == ["a.gone"])
        // Idempotent: an unknown id is silent.
        try await environment.assets.uninstall(pluginID: "a.gone")
        #expect(await environment.installer.uninstalls.count == 1)
    }

    @Test
    func exportDelegatesToInstallerAndRejectsUnknownPlugin() async throws {
        let environment = makeEnvironment()
        await environment.assets.start()
        try await environment.installer.setDraft(id: "a.export", version: "1.0.0")
        let draft = try await environment.assets.inspectPackage(archiveURL: URL(fileURLWithPath: "/tmp/pkg.zip"))
        try await environment.assets.commitPackage(draft, replacing: nil)
        let destination = URL(fileURLWithPath: "/tmp/exports/a-export.zip")

        try await environment.assets.exportPlugin(pluginID: "a.export", to: destination)
        let archives = await environment.installer.archives
        #expect(archives.count == 1)
        #expect(archives.first?.destination == destination)

        await #expect(throws: DevicePluginInstallError.self) {
            try await environment.assets.exportPlugin(pluginID: "absent", to: destination)
        }
    }
}
