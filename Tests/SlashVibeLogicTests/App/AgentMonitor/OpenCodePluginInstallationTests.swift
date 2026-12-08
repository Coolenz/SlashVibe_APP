import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Installation orchestration of the OpenCode plugin file form (install / refuse on conflict / drift / uninstall removes only its own files)
/// and jump (pick a TUI, anchor resend). Jump reads only the TUI holding records and does not go through the session store.
@Suite struct OpenCodePluginInstallationTests {

    struct Sandbox {
        let root: URL
        let pluginDirectory: URL
        let relay: URL
        let coordinator: HookInstaller

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("oc-install-\(UUID().uuidString)")
            let configRoot = root.appendingPathComponent("config/opencode")
            try FileManager.default.createDirectory(at: configRoot, withIntermediateDirectories: true)
            pluginDirectory = configRoot.appendingPathComponent("plugins/slashvibe")
            let bundledRelay = root.appendingPathComponent("bundle/hook-relay")
            try FileManager.default.createDirectory(at: bundledRelay.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("relay".utf8).write(to: bundledRelay)
            relay = root.appendingPathComponent("support/hook-relay")
            coordinator = HookInstaller(
                relayBundledURL: bundledRelay,
                relayDestinationURL: relay,
                manifestURL: root.appendingPathComponent("support/hook-manifest.json"),
                providers: [.init(
                    provider: "opencode",
                    configPath: pluginDirectory.path,
                    socketPath: root.appendingPathComponent("state/opencode.sock").path,
                    managedEvents: [],
                    format: .pluginFiles,
                    pluginFiles: OpenCodePluginTemplates.files,
                    pluginMarker: OpenCodePluginTemplates.marker,
                    pluginSubstitutions: [
                        OpenCodePluginTemplates.viewersDirectoryPlaceholder: root.appendingPathComponent("state/opencode-viewers").path,
                    ]
                )],
                slashvibeVersion: "test"
            )
        }

        func file(_ name: String) -> String? {
            try? String(contentsOf: pluginDirectory.appendingPathComponent(name), encoding: .utf8)
        }
    }

    @Test
    func installRendersBothPluginFilesWithPaths() async throws {
        let sandbox = try Sandbox()
        try await sandbox.coordinator.installProvider(named: "opencode")
        let server = try #require(sandbox.file("server.js"))
        let tui = try #require(sandbox.file("tui.js"))
        #expect(server.contains(sandbox.relay.path))
        #expect(server.contains("opencode.sock"))
        #expect(tui.contains("opencode-viewers"))
        for text in [server, tui] {
            #expect(text.contains(OpenCodePluginTemplates.marker))
            #expect(!text.contains("__SLASHVIBE_"))
        }
        let report = await sandbox.coordinator.startupHealthCheck(consentedProviders: ["opencode"])
        #expect(report.entries.map(\.status) == [.healthy])
    }

    @Test
    func foreignFileWithSameNameBlocksInstallWithoutPartialWrite() async throws {
        let sandbox = try Sandbox()
        try FileManager.default.createDirectory(at: sandbox.pluginDirectory, withIntermediateDirectories: true)
        try Data("// user plugin".utf8).write(to: sandbox.pluginDirectory.appendingPathComponent("tui.js"))
        await #expect(throws: HookInstaller.InstallError.pluginFileConflict(["tui.js"])) {
            try await sandbox.coordinator.installProvider(named: "opencode")
        }
        #expect(sandbox.file("server.js") == nil)
        #expect(sandbox.file("tui.js") == "// user plugin")
    }

    @Test
    func editedPluginFileReportsDriftAndReinstallHeals() async throws {
        let sandbox = try Sandbox()
        try await sandbox.coordinator.installProvider(named: "opencode")
        let server = sandbox.pluginDirectory.appendingPathComponent("server.js")
        try Data("// slashvibe-opencode-managed edited".utf8).write(to: server)
        let drifted = await sandbox.coordinator.startupHealthCheck(consentedProviders: ["opencode"])
        guard case .drift(let detail) = drifted.entries.first?.status else {
            Issue.record("expected drift, got \(drifted.entries)")
            return
        }
        #expect(detail.staleCommand)
        try await sandbox.coordinator.reconcileHealthReport(drifted)
        let healed = await sandbox.coordinator.startupHealthCheck(consentedProviders: ["opencode"])
        #expect(healed.entries.map(\.status) == [.healthy])
    }

    @Test
    func uninstallRemovesOnlyManagedFiles() async throws {
        let sandbox = try Sandbox()
        try await sandbox.coordinator.installProvider(named: "opencode")
        let userFile = sandbox.pluginDirectory.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: userFile)
        try await sandbox.coordinator.uninstallProvider(named: "opencode")
        #expect(sandbox.file("server.js") == nil)
        #expect(sandbox.file("tui.js") == nil)
        #expect(FileManager.default.fileExists(atPath: userFile.path))
    }

    // MARK: - jump

    private static func viewersDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oc-viewers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func writeViewer(
        in directory: URL, pid: Int32, sessionID: String?, termProgram: String = "Apple_Terminal", updatedAt: Double
    ) throws {
        var record: [String: Any] = [
            "pid": pid, "startedAt": 1_000_000, "tty": "/dev/ttys00\(pid)", "termProgram": termProgram, "updatedAt": updatedAt,
        ]
        if let sessionID { record["sessionID"] = sessionID }
        try JSONSerialization.data(withJSONObject: record).write(to: directory.appendingPathComponent("\(pid).json"))
    }

    private static func registry(_ directory: URL) -> OpenCodeViewerRegistry {
        OpenCodeViewerRegistry(directoryURL: directory, launchTime: { _ in .alive(Date(timeIntervalSince1970: 1_000)) })
    }

    @Test
    func jumpPrefersTuiShowingTheSessionThenMostRecentTui() async throws {
        let directory = try Self.viewersDirectory()
        try Self.writeViewer(in: directory, pid: 1, sessionID: "ses_a", updatedAt: 10)
        try Self.writeViewer(in: directory, pid: 2, sessionID: nil, updatedAt: 20)
        try Self.writeViewer(in: directory, pid: 3, sessionID: "ses_c", termProgram: "UnknownTerm", updatedAt: 30)
        let registry = Self.registry(directory)

        let showing = try #require(await registry.jumpTarget(sessionID: "ses_a"))
        #expect(showing.terminal == .appleTerminalTab(tty: "/dev/ttys001"))
        #expect(showing.commandPath.hasSuffix("1.cmd.json"))

        // No TUI is showing ses_b: take the TUI of the most recently switched session; TUIs whose terminal cannot be identified do not take part.
        let mostRecent = try #require(await registry.jumpTarget(sessionID: "ses_b"))
        #expect(mostRecent.terminal == .appleTerminalTab(tty: "/dev/ttys002"))
        let emptyDirectory = try Self.viewersDirectory()
        #expect(await Self.registry(emptyDirectory).jumpTarget(sessionID: "ses_a") == nil)
    }

    /// A session rebuilt from live frames after it ends loses its anchor:
    /// OpenCode live frames carry no anchor, and it is restored by resending every tick from the holding records; it is resent even if the session store does not exist.
    @Test
    func viewedSessionAnchorIsReassertedEveryTickWithoutSessionDatabase() async throws {
        let directory = try Self.viewersDirectory()
        try Self.writeViewer(in: directory, pid: 1, sessionID: "ses_a", updatedAt: 10)
        let ingress = OpenCodeSessionIngress(
            index: OpenCodeSessionIndexOwner(databaseURL: directory.appendingPathComponent("missing.db")),
            reachability: OpenCodeReachabilityDetector(viewers: Self.registry(directory))
        )
        await ingress.activate()
        await ingress.refresh()
        await ingress.refresh()
        await ingress.shutdown()

        var batches: [[AgentObservation]] = []
        for await batch in ingress.batches { batches.append(batch) }
        let expected = AgentObservationPayload.session(.jumpAnchor(.terminal(.openCodeSession(host: .appleTerminal, sessionID: "ses_a"))))
        #expect(batches.count == 2)
        for batch in batches {
            #expect(batch.map(\.payload) == [expected])
            #expect(batch.map(\.sessionID) == [SessionID(product: .openCode, productSessionID: "ses_a")])
            #expect(batch.map(\.evidence) == [.persistedRecord])
        }
    }

    @Test
    func reusedPidRecordIsDiscarded() async throws {
        let directory = try Self.viewersDirectory()
        try Self.writeViewer(in: directory, pid: 7, sessionID: "ses_a", updatedAt: 1)
        let registry = OpenCodeViewerRegistry(
            directoryURL: directory,
            launchTime: { _ in .alive(Date(timeIntervalSince1970: 9_999)) }
        )
        #expect(await registry.liveRecords() == .read([]))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("7.json").path))
    }

    @Test
    func unreadableRecordIsLeftOutAndTheReadStands() async throws {
        // A record that cannot be read is one TUI the channel cannot see: it is left out, and the read itself stands.
        let directory = try Self.viewersDirectory()
        try Self.writeViewer(in: directory, pid: 1, sessionID: "ses_a", updatedAt: 10)
        try Data("{broken".utf8).write(to: directory.appendingPathComponent("2.json"))

        let read = await Self.registry(directory).liveRecords()

        #expect(read.value?.map(\.pid) == [1])
    }

    @Test
    func missingDirectoryIsReportedMissing() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("oc-viewers-missing-\(UUID().uuidString)")

        #expect(await Self.registry(missing).liveRecords() == .missing)
    }
}
