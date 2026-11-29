import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeInfrastructure

/// HookInstaller orchestration tests: bootstrap of a provider missing from the manifest,
/// merge-back after a third-party wipe, and leaving a healthy install alone.
@Suite struct HookInstallerTests {

    private let dir: URL
    private let relayURL: URL
    private let bundledRelayURL: URL
    private let manifestURL: URL

    init() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hook-coordinator-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dir = dir
        self.relayURL = dir.appendingPathComponent("hook-relay")
        self.bundledRelayURL = dir.appendingPathComponent("bundled-relay")
        self.manifestURL = dir.appendingPathComponent("hook-manifest.json")
        try Data("deployed-old".utf8).write(to: relayURL)
        try Data("bundled-current".utf8).write(to: bundledRelayURL)
    }

    // MARK: - fixtures

    private func claudeSpec(statusLineSocketPath: String? = nil) -> HookInstaller.ProviderSpec {
        .init(
            provider: "claude",
            configPath: dir.appendingPathComponent("claude-settings.json").path,
            socketPath: "/tmp/test-claude-code.sock",
            managedEvents: HookConfigInstaller.claudeManagedEvents,
            format: .grouped,
            statusLineSocketPath: statusLineSocketPath
        )
    }

    private func codexSpec(
        featureFlagPath: String? = nil,
        managesHookTrust: Bool = false
    ) -> HookInstaller.ProviderSpec {
        .init(
            provider: "codex",
            configPath: dir.appendingPathComponent("codex-hooks.json").path,
            socketPath: "/tmp/test-codex-cli.sock",
            managedEvents: HookConfigInstaller.codexManagedEvents,
            format: .grouped,
            featureFlagPath: featureFlagPath,
            managesHookTrust: managesHookTrust
        )
    }

    private func makeCoordinator(
        providers: [HookInstaller.ProviderSpec],
        codexVersionProbe: (@Sendable () -> String?)? = nil
    ) -> HookInstaller {
        HookInstaller(
            relayBundledURL: bundledRelayURL,
            relayDestinationURL: relayURL,
            manifestURL: manifestURL,
            providers: providers,
            slashvibeVersion: "test",
            codexVersionProbe: codexVersionProbe
        )
    }

    /// Shape for a CLI that is not installed: configPath falls under a directory that "is only created on the CLI's first run".
    private func absentCLISpec() -> HookInstaller.ProviderSpec {
        .init(
            provider: "claude",
            configPath: dir.appendingPathComponent("absent-claude/settings.json").path,
            socketPath: "/tmp/test-claude-code.sock",
            managedEvents: HookConfigInstaller.claudeManagedEvents,
            format: .grouped
        )
    }

    private func commandSpec(_ spec: HookInstaller.ProviderSpec) -> HookCommandSpec {
        HookCommandSpec(
            relayPath: relayURL.path,
            socketPath: spec.socketPath,
            source: spec.provider,
            marker: "# slashvibe-\(spec.provider)-managed"
        )
    }

    private func installConfigToDisk(_ spec: HookInstaller.ProviderSpec) throws {
        let mutation = HookConfigInstaller.installConfig(
            existingData: nil,
            command: commandSpec(spec),
            events: spec.managedEvents,
            format: spec.format
        )
        try mutation.contents?.write(to: URL(fileURLWithPath: spec.configPath), options: .atomic)
    }

    private func manifestEntry(for spec: HookInstaller.ProviderSpec) throws -> HookManifestJournal.Manifest.Entry {
        .init(
            provider: spec.provider,
            configPath: spec.configPath,
            relayPath: relayURL.path,
            socketPath: spec.socketPath,
            hookCommand: HookConfigInstaller.command(for: spec.managedEvents[0], spec: commandSpec(spec)),
            managedEvents: spec.managedEvents.map(\.eventName),
            installedAt: Date()
        )
    }

    private func hookKeys(ofConfigAt path: String) throws -> [String] {
        let data = try #require(FileManager.default.contents(atPath: path))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: Any])
        return Array(hooks.keys).sorted()
    }

    // MARK: - bootstrap (in spec but not in manifest)

    @Test
    func claudeStatusLineIsInstalledRepairedAndRestoredWithProvider() async throws {
        let spec = claudeSpec(statusLineSocketPath: "/tmp/quota.sock")
        let configURL = URL(fileURLWithPath: spec.configPath)
        let original = Data("{\"statusLine\":{\"type\":\"command\",\"command\":\"third-party-statusline\"},\"theme\":\"dark\"}".utf8)
        try original.write(to: configURL)
        let coordinator = makeCoordinator(providers: [spec])
        try await coordinator.installProvider(named: "claude")
        let installed = try Data(contentsOf: configURL)
        #expect(ClaudeStatusLineConfig.isInstalled(
            existingData: installed, relayPath: relayURL.path, socketPath: "/tmp/quota.sock"
        ))
        let healthy = await coordinator.startupHealthCheck(consentedProviders: ["claude"])
        #expect(healthy.entries.first?.status == .healthy)

        // hooks are healthy but statusLine is missing: an upgraded old install / third-party rewrite must also be detected.
        var overwritten = try #require(JSONSerialization.jsonObject(with: installed) as? [String: Any])
        overwritten["statusLine"] = ["type": "command", "command": "new-statusline", "padding": 3]
        try JSONSerialization.data(withJSONObject: overwritten).write(to: configURL)
        let drift = await coordinator.startupHealthCheck(consentedProviders: ["claude"])
        #expect(drift.entries.first?.status != .healthy)
        try await coordinator.reconcileHealthReport(drift)
        try await coordinator.uninstallProvider(named: "claude")
        let restored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as? [String: Any])
        let status = try #require(restored["statusLine"] as? [String: Any])
        #expect(status["command"] as? String == "new-statusline")
        #expect(status["padding"] as? Int == 3)
        #expect(restored["theme"] as? String == "dark")
        #expect(restored["hooks"] == nil)
    }

    @Test
    func invalidClaudeSettingsAreLeftIntactWhenInstallingStatusLine() async throws {
        let spec = claudeSpec(statusLineSocketPath: "/tmp/quota.sock")
        let configURL = URL(fileURLWithPath: spec.configPath)
        let original = Data("invalid settings".utf8)
        try original.write(to: configURL)
        let coordinator = makeCoordinator(providers: [spec])
        await #expect(throws: ClaudeStatusLineConfig.ConfigError.invalidSettings) {
            try await coordinator.installProvider(named: "claude")
        }
        #expect(try Data(contentsOf: configURL) == original)
    }

    @Test
    func providerAbsentFromManifestIsBootstrappedAndInstalledByReconcile() async throws {
        // Simulates an existing install from before Claude was integrated: the manifest records only codex, and the codex config is present (healthy)
        let codex = codexSpec()
        try installConfigToDisk(codex)
        try HookManifestJournal.save(
            .init(version: 1, slashvibeVersion: "test", installedAt: Date(), entries: [try manifestEntry(for: codex)]),
            url: manifestURL
        )

        let coordinator = makeCoordinator(providers: [codex, claudeSpec()])
        let report = await coordinator.startupHealthCheck(consentedProviders: ["claude", "codex"])

        let claudeHealth = try #require(report.entries.first { $0.provider == "claude" })
        guard case .drift(let detail) = claudeHealth.status else {
            Issue.record("expected drift for un-manifested provider, got \(claudeHealth.status)")
            return
        }
        #expect(detail.missingEvents.count == HookConfigInstaller.claudeManagedEvents.count)

        try await coordinator.reconcileHealthReport(report)

        let keys = try hookKeys(ofConfigAt: claudeSpec().configPath)
        #expect(keys.count == HookConfigInstaller.claudeManagedEvents.count)
        let saved = try #require(HookManifestJournal.load(url: manifestURL))
        #expect(saved.entries.map(\.provider).sorted() == ["claude", "codex"])
    }

    // MARK: - wipe merge-back

    /// The two third-party wipe shapes share one repair path: whole-file deletion is reported as providerNotInstalled,
    /// a rewritten hooks section is reported as drift; reconcile restores the managed entries in both, and the rewritten-section shape also
    /// keeps the third-party Notification.
    enum ConfigWipe: Sendable, CaseIterable {
        case fileRemoved
        case hooksSection
    }

    @Test(arguments: ConfigWipe.allCases)
    func wipedConfigIsReinstalledOnReconcile(wipe: ConfigWipe) async throws {
        let claude = claudeSpec()
        try installConfigToDisk(claude)
        try HookManifestJournal.save(
            .init(version: 1, slashvibeVersion: "test", installedAt: Date(), entries: [try manifestEntry(for: claude)]),
            url: manifestURL
        )
        switch wipe {
        case .fileRemoved:
            // Third-party wipe: the whole config file is deleted
            try FileManager.default.removeItem(atPath: claude.configPath)
        case .hooksSection:
            // Third party rewrites the hooks section: managed entries are all cleared, only their own Notification is left
            let thirdPartyGroup: [String: Any] = [
                "matcher": "*",
                "hooks": [
                    ["type": "command", "command": "/bin/sh -c 'third-party-bridge --source claude'"]
                ] as [Any],
            ]
            let thirdPartyOnly: [String: Any] = [
                "hooks": ["Notification": [thirdPartyGroup] as [Any]]
            ]
            let wiped = try JSONSerialization.data(withJSONObject: thirdPartyOnly, options: [.prettyPrinted, .sortedKeys])
            try wiped.write(to: URL(fileURLWithPath: claude.configPath), options: .atomic)
        }

        let coordinator = makeCoordinator(providers: [claude])
        let report = await coordinator.startupHealthCheck(consentedProviders: ["claude", "codex"])
        let health = try #require(report.entries.first)
        if case .fileRemoved = wipe {
            guard case .providerNotInstalled = health.status else {
                Issue.record("expected providerNotInstalled, got \(health.status)")
                return
            }
        }

        try await coordinator.reconcileHealthReport(report)

        let keys = try hookKeys(ofConfigAt: claude.configPath)
        switch wipe {
        case .fileRemoved:
            #expect(keys.count == HookConfigInstaller.claudeManagedEvents.count)
        case .hooksSection:
            // managed entries all return + the third-party Notification is kept
            #expect(keys.count == HookConfigInstaller.claudeManagedEvents.count + 1)
            #expect(keys.contains("Notification"))
            #expect(keys.contains("PermissionRequest"))
        }
    }

    // MARK: - Switch model (consent-driven + idempotent flag + trust)

    /// Install red line: at most one `hooks = true` in `config.toml` — repeated installs do not produce a second one.
    /// The user explicitly set `hooks = false`: not silently overridden; install reports userDisabledCodexHooks and the file is left as is.
    @Test
    func userDisabledHooksFailsLoudlyWithoutOverwrite() async throws {
        let flagPath = dir.appendingPathComponent("codex-config.toml").path
        let original = "# User's own config\n\n[features]\nhooks = false\n"
        try original.write(to: URL(fileURLWithPath: flagPath), atomically: true, encoding: .utf8)

        let codex = codexSpec(featureFlagPath: flagPath, managesHookTrust: false)
        let coordinator = makeCoordinator(providers: [codex], codexVersionProbe: { "codex-cli 0.149.1" })
        do {
            _ = try await coordinator.installProvider(named: "codex")
            Issue.record("expected userDisabledCodexHooks")
        } catch {
            guard case HookInstaller.InstallError.userDisabledCodexHooks = error else {
                Issue.record("unexpected error \(error)")
                return
            }
        }
        let after = try String(contentsOf: URL(fileURLWithPath: flagPath), encoding: .utf8)
        #expect(after == original)
    }

    /// Self-healing: a stray `hooks = true` left by an earlier version (inside another table, forming a duplicate TOML key that makes
    /// Codex config parsing fail) is removed on install, and the single valid flag is added inside `[features]`.
    /// Trust entries: after install they are written to the hooks.state subtable; repeated installs update in place without duplicating subtables.
    @Test
    func installWritesCodexTrustEntriesIdempotently() async throws {
        let flagPath = dir.appendingPathComponent("codex-config.toml").path
        let codex = codexSpec(featureFlagPath: flagPath, managesHookTrust: true)
        let coordinator = makeCoordinator(providers: [codex], codexVersionProbe: { "codex-cli 0.149.1" })

        _ = try await coordinator.installProvider(named: "codex")
        let first = try String(contentsOf: URL(fileURLWithPath: flagPath), encoding: .utf8)
        let expectedKey = "\(codex.configPath):session_start:0:0"
        #expect(first.contains("[hooks.state.\"\(expectedKey)\"]"))

        _ = try await coordinator.installProvider(named: "codex")
        let second = try String(contentsOf: URL(fileURLWithPath: flagPath), encoding: .utf8)
        #expect(second.ranges(of: "[hooks.state.\"\(expectedKey)\"]").count == 1)
    }

    enum TrustDamage: Sendable, CaseIterable {
        case staleHash
        case wipedEntries
    }

    /// The two forms of trust invalidation (stale hash / entry wiped as a whole) are reported as drift by the health check
    /// (hooks.json itself has no drift); reconcile reinstall repairs — config.toml gets the trust
    /// entry backfilled in place; in the stale form hooks.json is not written back; after the repair a further reconcile does not write back.
    @Test(arguments: TrustDamage.allCases)
    func trustDamageReportsDriftAndReconcileHeals(damage: TrustDamage) async throws {
        let flagPath = dir.appendingPathComponent("codex-config.toml").path
        let codex = codexSpec(featureFlagPath: flagPath, managesHookTrust: true)
        let coordinator = makeCoordinator(providers: [codex], codexVersionProbe: { "codex-cli 0.149.1" })
        let key = "\(codex.configPath):session_start:0:0"
        switch damage {
        case .staleHash:
            try installConfigToDisk(codex)
            try HookManifestJournal.save(
                .init(version: 1, slashvibeVersion: "test", installedAt: Date(), entries: [try manifestEntry(for: codex)]),
                url: manifestURL
            )
            try "[hooks.state.\"\(key)\"]\ntrusted_hash = \"sha256:stale\"\n"
                .write(to: URL(fileURLWithPath: flagPath), atomically: true, encoding: .utf8)
        case .wipedEntries:
            _ = try await coordinator.installProvider(named: "codex")
            // wipe: config.toml is rewritten and all trust entries are gone
            try "# rewritten by third party\n".write(to: URL(fileURLWithPath: flagPath), atomically: true, encoding: .utf8)
        }

        let report = await coordinator.startupHealthCheck(consentedProviders: ["codex"])
        guard case .drift(let detail) = try #require(report.entries.first).status else {
            Issue.record("expected drift for damaged trust entries")
            return
        }
        #expect(detail.missingEvents == ["codexTrust"])
        let hooksBefore = try #require(FileManager.default.contents(atPath: codex.configPath))

        try await coordinator.reconcileHealthReport(report)

        let config = try String(contentsOf: URL(fileURLWithPath: flagPath), encoding: .utf8)
        #expect(!config.contains("sha256:stale"))
        #expect(config.contains("[hooks.state.\"\(key)\"]"))
        if case .staleHash = damage {
            // Reinstall touches only config.toml: hooks.json is not written back because of it.
            #expect(FileManager.default.contents(atPath: codex.configPath) == hooksBefore)
        }

        // Recheck health after repair; another reconcile does not rewrite config.toml.
        let healed = try #require(FileManager.default.contents(atPath: flagPath))
        let after = await coordinator.startupHealthCheck(consentedProviders: ["codex"])
        #expect(after.entries.first?.status == .healthy)
        try await coordinator.reconcileHealthReport(after)
        #expect(FileManager.default.contents(atPath: flagPath) == healed)
    }

    /// When the version gate blocks, the install ends as "trust pending": the health check reads healthy (no drift patrol,
    /// otherwise the repair could never succeed and the consecutive-failure count would push monitoring into the auto-off loop); while the version gate still blocks,
    /// reconcile restates the failure and the marker stays. After codex passes the version gate, a healthy reconcile's trust
    /// restatement succeeds and the manifest's pending marker is cleared; from then on a third party wiping the trust entry is caught by the patrol again.
    @Test
    func trustPendingLifecycleExemptsDriftThenClearsAfterUpgrade() async throws {
        let flagPath = dir.appendingPathComponent("codex-config.toml").path
        let codex = codexSpec(featureFlagPath: flagPath, managesHookTrust: true)
        let probe = VersionProbeStub()
        let coordinator = makeCoordinator(providers: [codex], codexVersionProbe: { probe.output })
        probe.output = "codex-cli 0.128.0\n"
        _ = try await coordinator.installProvider(named: "codex")

        let report = await coordinator.startupHealthCheck(consentedProviders: ["codex"])
        #expect(report.entries.first?.status == .healthy)
        #expect(HookManifestJournal.load(url: manifestURL)?.entries.first?.trustPendingReason != nil)

        try await coordinator.reconcileHealthReport(report)
        #expect(HookManifestJournal.load(url: manifestURL)?.entries.first?.trustPendingReason != nil)

        probe.output = "codex-cli 0.149.1\n"
        let healthy = await coordinator.startupHealthCheck(consentedProviders: ["codex"])
        #expect(healthy.entries.first?.status == .healthy)
        try await coordinator.reconcileHealthReport(healthy)
        #expect(HookManifestJournal.load(url: manifestURL)?.entries.first?.trustPendingReason == nil)
        let config = try String(contentsOf: URL(fileURLWithPath: flagPath), encoding: .utf8)
        #expect(config.contains("[hooks.state."))

        try "# rewritten by third party\n".write(to: URL(fileURLWithPath: flagPath), atomically: true, encoding: .utf8)
        let drift = await coordinator.startupHealthCheck(consentedProviders: ["codex"])
        guard case .drift(let detail) = try #require(drift.entries.first).status else {
            Issue.record("expected drift after trust wipe post-unpend")
            return
        }
        #expect(detail.missingEvents == ["codexTrust"])
    }

    /// Uninstall: removes managed entries and trust entries, third-party hooks are kept as is.
    @Test
    func uninstallRemovesManagedEntriesAndTrustKeepsThirdParty() async throws {
        let flagPath = dir.appendingPathComponent("codex-config.toml").path
        let codex = codexSpec(featureFlagPath: flagPath, managesHookTrust: true)
        let thirdPartyGroup: [String: Any] = [
            "matcher": ".*",
            "hooks": [["type": "command", "command": "/bin/other-tool hook", "timeout": 10]] as [Any],
        ]
        let withThirdParty: [String: Any] = ["hooks": ["Stop": [thirdPartyGroup] as [Any]]]
        try JSONSerialization.data(withJSONObject: withThirdParty)
            .write(to: URL(fileURLWithPath: codex.configPath), options: .atomic)

        let coordinator = makeCoordinator(providers: [codex], codexVersionProbe: { "codex-cli 0.149.1" })
        _ = try await coordinator.installProvider(named: "codex")
        try await coordinator.uninstallProvider(named: "codex")

        let data = try #require(FileManager.default.contents(atPath: codex.configPath))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: Any])
        let stopGroups = try #require(hooks["Stop"] as? [[String: Any]])
        #expect(stopGroups.count == 1)
        let command = try #require(
            ((stopGroups[0]["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        )
        #expect(!command.contains("slashvibe"))

        let config = try String(contentsOf: URL(fileURLWithPath: flagPath), encoding: .utf8)
        #expect(!config.contains("[hooks.state.\"\(codex.configPath)"))
    }

    /// Consent filter: a provider without consent does not enter the health report; a missing manifest reports drift only for consenting providers.
    @Test
    func startupHealthCheckOnlyCoversConsentedProviders() async throws {
        let coordinator = makeCoordinator(providers: [codexSpec(), claudeSpec()])

        let emptyConsent = await coordinator.startupHealthCheck(consentedProviders: [])
        #expect(emptyConsent.entries.isEmpty)

        let codexOnly = await coordinator.startupHealthCheck(consentedProviders: ["codex"])
        #expect(codexOnly.entries.map(\.provider) == ["codex"])
    }

    // MARK: - CLI not installed (providerNotPresent)

    enum CLIState: Sendable, CaseIterable {
        case neverInstalled
        case uninstalledWithStaleManifest
    }

    /// CLI not installed = a normal state: install reports no error and writes no config, and the health check reports providerNotPresent
    /// rather than drift. Stale entries in the manifest are reported as CLI-not-installed and removed by reconcile;
    /// a directory that does not exist is not reinstalled; once the user installs the CLI (the directory appears) the bootstrap branch installs automatically.
    @Test(arguments: CLIState.allCases)
    func absentCLIDefersInstallUntilCLIAppears(state: CLIState) async throws {
        let claude = absentCLISpec()
        let configURL = URL(fileURLWithPath: claude.configPath)
        switch state {
        case .neverInstalled:
            break
        case .uninstalledWithStaleManifest:
            try FileManager.default.createDirectory(
                at: configURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try installConfigToDisk(claude)
            try HookManifestJournal.save(
                .init(version: 1, slashvibeVersion: "test", installedAt: Date(), entries: [try manifestEntry(for: claude)]),
                url: manifestURL
            )
            try FileManager.default.removeItem(atPath: configURL.deletingLastPathComponent().path)
        }

        let coordinator = makeCoordinator(providers: [claude])

        if case .neverInstalled = state {
            let outcome = try await coordinator.installProvider(named: "claude")
            #expect(outcome.trustPendingReason == nil)
            #expect(!FileManager.default.fileExists(atPath: claude.configPath))
            #expect(HookManifestJournal.load(url: manifestURL)?.entries.isEmpty ?? true)
        }

        let claudePresent = await coordinator.cliPresent(named: "claude")
        #expect(!claudePresent)
        let report = await coordinator.startupHealthCheck(consentedProviders: ["claude"])
        #expect(report.entries.first?.status == .providerNotPresent)
        try await coordinator.reconcileHealthReport(report)
        #expect(!FileManager.default.fileExists(atPath: claude.configPath))
        #expect(HookManifestJournal.load(url: manifestURL)?.entries.isEmpty ?? true)

        switch state {
        case .neverInstalled:
            // Directory appears = CLI installed: the next health-check beat goes through bootstrap drift, and reconcile installs.
            try FileManager.default.createDirectory(
                at: configURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let claudePresentAfterInstall = await coordinator.cliPresent(named: "claude")
            #expect(claudePresentAfterInstall)
            let bootstrap = await coordinator.startupHealthCheck(consentedProviders: ["claude"])
            guard case .drift(let detail) = try #require(bootstrap.entries.first).status else {
                Issue.record("expected drift after config dir appeared")
                return
            }
            #expect(detail.missingEvents.count == HookConfigInstaller.claudeManagedEvents.count)
            try await coordinator.reconcileHealthReport(bootstrap)
            let keys = try hookKeys(ofConfigAt: claude.configPath)
            #expect(keys.count == HookConfigInstaller.claudeManagedEvents.count)
        case .uninstalledWithStaleManifest:
            // Directory is gone: no reinstall, the manifest stays empty.
            #expect(HookManifestJournal.load(url: manifestURL)?.entries.isEmpty ?? true)
        }
    }

    /// A single provider's install failure (config write error) does not affect the other provider: reconcile does not throw,
    /// the successful one still writes config and manifest as usual, and the failed one writes no entry and is left for a retry on the next tick.
    @Test
    func reconcileIsolatesPerProviderInstallFailure() async throws {
        // Use "the parent path is a regular file" to produce a deterministic write failure (the directory exists, passing the CLI-not-installed check).
        let blockedPath = dir.appendingPathComponent("blocked-parent").path
        try Data("file-not-dir".utf8).write(to: URL(fileURLWithPath: blockedPath))
        let blockedClaude = HookInstaller.ProviderSpec(
            provider: "claude",
            configPath: blockedPath + "/settings.json",
            socketPath: "/tmp/test-claude-code.sock",
            managedEvents: HookConfigInstaller.claudeManagedEvents,
            format: .grouped
        )
        let codex = codexSpec()
        let coordinator = makeCoordinator(providers: [blockedClaude, codex])

        let report = await coordinator.startupHealthCheck(consentedProviders: ["claude", "codex"])
        #expect(report.entries.count == 2)
        try await coordinator.reconcileHealthReport(report)

        #expect(FileManager.default.fileExists(atPath: codex.configPath))
        let saved = try #require(HookManifestJournal.load(url: manifestURL))
        #expect(saved.entries.map(\.provider) == ["codex"])
    }
}

/// Version gate stub: simulates a codex upgrade midway through a test. Reads and writes are serialized by the test flow, with no concurrency races.
private final class VersionProbeStub: @unchecked Sendable {
    var output: String?
}
