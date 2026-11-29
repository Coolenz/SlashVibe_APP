import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
@testable import SlashVibeApp
import Testing

/// HookIntegrationStore consent default: on first install (key never written) all are on by default;
/// the user's explicit choice (including all off) once persisted always overrides the default.
@Suite @MainActor struct HookIntegrationStoreConsentTests {

    private let consentKey = "agentIntegration.enabledProviders"

    /// The installer is touched only on toggle operations; default-value assertions do not touch disk, so an empty shell with a temp path suffices.
    private func makeStore(
        defaults: UserDefaults
    ) -> HookIntegrationStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hook-store-consent-\(UUID().uuidString)", isDirectory: true)
        let installer = HookInstaller(
            relayBundledURL: dir.appendingPathComponent("bundled-relay"),
            relayDestinationURL: dir.appendingPathComponent("hook-relay"),
            manifestURL: dir.appendingPathComponent("hook-manifest.json"),
            providers: [],
            slashvibeVersion: "test"
        )
        return HookIntegrationStore(defaults: defaults, installer: installer)
    }

    @Test
    func freshInstallWritesNothingUntilUserDecides() {
        let ephemeral = makeEphemeralDefaults()
        let store = makeStore(defaults: ephemeral.defaults)
        #expect(!store.isEnabled(.claudeCode))
        #expect(!store.isEnabled(.codex))
        #expect(store.needsDecision)
        #expect(ephemeral.defaults.stringArray(forKey: consentKey) == nil)
    }

    @Test
    func grokBotIsOnByDefaultAndItsSwitchPersistsOutsideTheConsentSet() {
        let ephemeral = makeEphemeralDefaults()
        let store = makeStore(defaults: ephemeral.defaults)
        var callbacks = 0
        store.onConsentChanged = { _ in callbacks += 1 }
        #expect(store.grokBotEnabled)

        store.setGrokBotEnabled(false)
        #expect(!store.grokBotEnabled)
        #expect(callbacks == 1)
        #expect(ephemeral.defaults.stringArray(forKey: consentKey) == nil)
        #expect(!makeStore(defaults: ephemeral.defaults).grokBotEnabled)

        store.setGrokBotEnabled(false)
        #expect(callbacks == 1)
    }

    @Test
    func declineIsPersistedAndNotAskedAgain() {
        let ephemeral = makeEphemeralDefaults()
        let store = makeStore(defaults: ephemeral.defaults)
        store.decide(connect: false)
        #expect(!store.needsDecision)
        #expect(ephemeral.defaults.stringArray(forKey: consentKey) == [])
        #expect(!makeStore(defaults: ephemeral.defaults).needsDecision)
    }

    @Test
    func existingInstallFromDefaultOnEraKeepsBothProviders() {
        let ephemeral = makeEphemeralDefaults()
        ephemeral.defaults.set(true, forKey: OnboardingStateStore.completionStorageKey)
        let store = makeStore(defaults: ephemeral.defaults)
        #expect(store.isEnabled(.claudeCode))
        #expect(store.isEnabled(.codex))
        #expect(!store.needsDecision)
        #expect(ephemeral.defaults.stringArray(forKey: consentKey) == ["claude", "codex"])
    }

    @Test
    func persistedChoiceOverridesDefaultOn() {
        let ephemeral = makeEphemeralDefaults()
        ephemeral.defaults.set(["codex"], forKey: consentKey)
        let store = makeStore(defaults: ephemeral.defaults)
        #expect(!store.isEnabled(.claudeCode))
        #expect(store.isEnabled(.codex))
    }

    /// After a toggle operation persists consent, `onConsentChanged` fires (the monitoring runtime starts/stops the data plane accordingly);
    /// the initial value does not go through this path. Goes through the real install/uninstall path (temp directory).
    @Test
    func consentChangeCallbackFiresAfterToggle() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("hook-store-consent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let bundledRelay = base.appendingPathComponent("bundled-relay")
        try Data("relay".utf8).write(to: bundledRelay)
        let installer = HookInstaller(
            relayBundledURL: bundledRelay,
            relayDestinationURL: base.appendingPathComponent("hook-relay"),
            manifestURL: base.appendingPathComponent("hook-manifest.json"),
            providers: [
                .init(
                    provider: "claude",
                    configPath: base.appendingPathComponent("claude-settings.json").path,
                    socketPath: "/tmp/hook-store-consent-claude.sock",
                    managedEvents: HookConfigInstaller.claudeManagedEvents,
                    format: .grouped
                ),
                .init(
                    provider: "codex",
                    configPath: base.appendingPathComponent("codex-hooks.json").path,
                    socketPath: "/tmp/hook-store-consent-codex.sock",
                    managedEvents: HookConfigInstaller.codexManagedEvents,
                    format: .grouped
                ),
            ],
            slashvibeVersion: "test"
        )
        let ephemeral = makeEphemeralDefaults()
        ephemeral.defaults.set(["claude", "codex"], forKey: consentKey)
        let store = HookIntegrationStore(defaults: ephemeral.defaults, installer: installer)
        var received: [Set<String>] = []
        store.onConsentChanged = { received.append($0) }

        store.setEnabled(false, for: .claudeCode)
        while store.isInFlight(.claudeCode) { await Task.yield() }
        #expect(received.count == 1)
        #expect(received.first == ["codex"])

        store.setEnabled(true, for: .claudeCode)
        while store.isInFlight(.claudeCode) { await Task.yield() }
        #expect(received.count == 2)
        #expect(received.last == ["claude", "codex"])
    }

    /// Failure copy is attributed per provider: a claude install failure's red text does not leak to the codex row;
    /// subsequent normal toggles of codex clear only its own copy.
    @Test
    func failureTextIsScopedToProvider() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("hook-store-consent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let bundledRelay = base.appendingPathComponent("bundled-relay")
        try Data("relay".utf8).write(to: bundledRelay)
        // The parent path of the claude config is a regular file: the path exists (passes the CLI-not-installed check) but writing the config
        // is bound to fail, and a real install failure injects the failure copy.
        let blockedParent = base.appendingPathComponent("blocked-parent")
        try Data("file-not-dir".utf8).write(to: blockedParent)
        let installer = HookInstaller(
            relayBundledURL: bundledRelay,
            relayDestinationURL: base.appendingPathComponent("hook-relay"),
            manifestURL: base.appendingPathComponent("hook-manifest.json"),
            providers: [
                .init(
                    provider: "claude",
                    configPath: blockedParent.appendingPathComponent("claude-settings.json").path,
                    socketPath: "/tmp/hook-store-consent-claude.sock",
                    managedEvents: HookConfigInstaller.claudeManagedEvents,
                    format: .grouped
                ),
                .init(
                    provider: "codex",
                    configPath: base.appendingPathComponent("codex-hooks.json").path,
                    socketPath: "/tmp/hook-store-consent-codex.sock",
                    managedEvents: HookConfigInstaller.codexManagedEvents,
                    format: .grouped
                ),
            ],
            slashvibeVersion: "test"
        )
        let ephemeral = makeEphemeralDefaults()
        ephemeral.defaults.set(["codex"], forKey: consentKey)
        let store = HookIntegrationStore(defaults: ephemeral.defaults, installer: installer)

        store.setEnabled(true, for: .claudeCode)
        while store.isInFlight(.claudeCode) { await Task.yield() }
        #expect(store.lastFailureText(for: .claudeCode) != nil)
        #expect(store.lastFailureText(for: .codex) == nil)

        store.setEnabled(false, for: .codex)
        while store.isInFlight(.codex) { await Task.yield() }
        #expect(store.lastFailureText(for: .claudeCode) != nil)
        #expect(store.lastFailureText(for: .codex) == nil)
    }

    /// When the CLI is not installed consent still takes effect: no failure copy, the "CLI not installed" hint is in place; it clears
    /// on refresh once the config directory appears. The toggle panel uses this to show the inline gray text "Connects automatically after install".
    @Test
    func cliAbsentHintTracksDiskPresence() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("hook-store-consent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let bundledRelay = base.appendingPathComponent("bundled-relay")
        try Data("relay".utf8).write(to: bundledRelay)
        let installer = HookInstaller(
            relayBundledURL: bundledRelay,
            relayDestinationURL: base.appendingPathComponent("hook-relay"),
            manifestURL: base.appendingPathComponent("hook-manifest.json"),
            providers: [
                .init(
                    provider: "claude",
                    configPath: base.appendingPathComponent("absent-claude")
                        .appendingPathComponent("claude-settings.json").path,
                    socketPath: "/tmp/hook-store-consent-claude.sock",
                    managedEvents: HookConfigInstaller.claudeManagedEvents,
                    format: .grouped
                ),
                .init(
                    provider: "codex",
                    configPath: base.appendingPathComponent("codex-hooks.json").path,
                    socketPath: "/tmp/hook-store-consent-codex.sock",
                    managedEvents: HookConfigInstaller.codexManagedEvents,
                    format: .grouped
                ),
            ],
            slashvibeVersion: "test"
        )
        let ephemeral = makeEphemeralDefaults()
        ephemeral.defaults.set(["claude", "codex"], forKey: consentKey)
        let store = HookIntegrationStore(defaults: ephemeral.defaults, installer: installer)

        await store.refreshCLIPresence()
        #expect(store.isCLIAbsent(.claudeCode))
        #expect(!store.isCLIAbsent(.codex))

        // Re-enable the toggle while the CLI is not installed: consent is persisted, no failure copy (distinct from a real install failure).
        store.setEnabled(false, for: .claudeCode)
        while store.isInFlight(.claudeCode) { await Task.yield() }
        store.setEnabled(true, for: .claudeCode)
        while store.isInFlight(.claudeCode) { await Task.yield() }
        #expect(store.isEnabled(.claudeCode))
        #expect(store.lastFailureText(for: .claudeCode) == nil)

        // Config directory appears = CLI installed: the hint clears after refresh.
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("absent-claude"),
            withIntermediateDirectories: true
        )
        await store.refreshCLIPresence()
        #expect(!store.isCLIAbsent(.claudeCode))
    }
}
