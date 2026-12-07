import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `ClaudeTerminalAnchorResolver` (jump reverse resolution): registry -> pid -> tty/host ->
/// `JumpAnchor`. Reuses `CodexCLIWindowDetector.resolveHost` / `reconstructJumpAnchor`.
@Suite struct ClaudeTerminalAnchorResolverTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)
    private let sessionID = SessionID(product: .claudeCode, productSessionID: "session-1")

    // MARK: - Main reverse-resolution chain

    @Test
    func heldInteractiveSessionResolvesTerminalAnchor() async throws {
        let dir = try Self.makeRegistryDir(entries: [(
            "5001",
            ["pid": 5001, "sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis]
        )])
        let resolver = Self.makeResolver(
            registryDir: dir, livePIDs: [5001],
            tty: "/dev/ttys007",
            hostCommand: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")

        let anchor = await resolver.anchor(for: sessionID)

        #expect(anchor == .terminal(.appleTerminalTab(tty: "/dev/ttys007")))
    }

    @Test(arguments: ["deadPID", "unavailableRegistry"])
    func absentEvidenceYieldsNoAnchor(scenario: String) async throws {
        if scenario == "deadPID" {
            // SIGKILL orphan entry: the file exists but the process is no longer in the live set.
            let dir = try Self.makeRegistryDir(entries: [(
                "5001",
                ["pid": 5001, "sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis]
            )])
            let resolver = Self.makeResolver(registryDir: dir, livePIDs: [], tty: "/dev/ttys007")
            #expect(await resolver.anchor(for: sessionID) == nil)
        } else {
            // Registry unavailable: there is no entry to infer from.
            let missing = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("sv-absent-\(UUID().uuidString.prefix(6))", isDirectory: true)
            let resolver = Self.makeResolver(registryDir: missing, livePIDs: [5001], tty: "/dev/ttys007")
            #expect(await resolver.anchor(for: sessionID) == nil)
        }
    }

    @Test
    func unknownHostYieldsNoAnchor() async throws {
        // Inside tmux / unknown host: do not construct a dead anchor.
        let dir = try Self.makeRegistryDir(entries: [(
            "5001",
            ["pid": 5001, "sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis]
        )])
        let resolver = Self.makeResolver(
            registryDir: dir, livePIDs: [5001], tty: "/dev/ttys007",
            hostCommand: "/usr/bin/ssh")

        #expect(await resolver.anchor(for: sessionID) == nil)
    }

    @Test
    func missingTTYFallsBackToHostLevelAnchor() async throws {
        // tty missing (piped input etc.): degrade to a host-level anchor, without losing the jump capability.
        let dir = try Self.makeRegistryDir(entries: [(
            "5001",
            ["pid": 5001, "sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis]
        )])
        let resolver = Self.makeResolver(
            registryDir: dir, livePIDs: [5001], tty: nil,
            hostCommand: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")

        #expect(await resolver.anchor(for: sessionID) == .terminal(.application(.appleTerminal)))
    }

    // MARK: - tty resolution

    @Test
    func ttyDeviceParsesLsofStdioOutput() {
        let tty = ClaudeTerminalAnchorResolver.ttyDevice(
            pid: 5001,
            runExecutable: { _, _ in "n/dev/ttys007\n" })

        #expect(tty == "/dev/ttys007")
    }

    // MARK: - GUI deep-link reverse resolution

    @Test
    func guiSessionAnchorFiresWhenAppRunningAndInList() async throws {
        // CLI holds nothing (registry empty) + desktop app running + cliSessionId in the GUI list -> session deep link.
        let storeDir = try Self.makeStoreDir()
        try Self.writeGuiEntry(root: storeDir, cliSessionId: "session-1", cwd: "/Users/me/proj")
        let resolver = Self.makeResolver(
            registryDir: try Self.makeRegistryDir(entries: []),
            livePIDs: [], tty: nil,
            guiStoreDir: storeDir, isAppRunning: true
        )

        #expect(await resolver.anchor(for: sessionID) == .application(.claudeDesktopSession(sessionID: "session-1")))
    }

    @Test(arguments: ["appNotRunning", "sessionNotInList"])
    func guiDeepLinkRequiresRunningAppAndListMembership(scenario: String) async throws {
        // app not running → no GUI target is claimed (the session is not open in the GUI, an honest nil); in the list it is
        // another session → that session is not in the GUI list → nil.
        let appRunning = scenario == "sessionNotInList"
        let storeDir = try Self.makeStoreDir()
        try Self.writeGuiEntry(
            root: storeDir,
            cliSessionId: appRunning ? "other-session" : "session-1",
            cwd: "/p")
        let resolver = Self.makeResolver(
            registryDir: try Self.makeRegistryDir(entries: []),
            livePIDs: [], tty: nil,
            guiStoreDir: storeDir, isAppRunning: appRunning
        )

        #expect(await resolver.anchor(for: sessionID) == nil)
    }

    @Test
    func cliAnchorTakesPriorityOverGuiWhenBothAvailable() async throws {
        // CLI holds + GUI also in the list -> CLI takes priority and jumps to the terminal (design/perception.md "JumpAnchor").
        let storeDir = try Self.makeStoreDir()
        try Self.writeGuiEntry(root: storeDir, cliSessionId: "session-1", cwd: "/p")
        let dir = try Self.makeRegistryDir(entries: [(
            "5001",
            ["pid": 5001, "sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis]
        )])
        let resolver = Self.makeResolver(
            registryDir: dir, livePIDs: [5001], tty: "/dev/ttys007",
            hostCommand: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
            guiStoreDir: storeDir, isAppRunning: true
        )

        #expect(await resolver.anchor(for: sessionID) == .terminal(.appleTerminalTab(tty: "/dev/ttys007")))
    }

    @Test
    func guiAnchorStillResolvesWhenRegistryUnavailable() async throws {
        // An unavailable registry no longer blocks the GUI branch (the GUI list is an independent evidence source).
        let storeDir = try Self.makeStoreDir()
        try Self.writeGuiEntry(root: storeDir, cliSessionId: "session-1", cwd: "/p")
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sv-absent-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let resolver = Self.makeResolver(
            registryDir: missing, livePIDs: [], tty: nil,
            guiStoreDir: storeDir, isAppRunning: true
        )

        #expect(await resolver.anchor(for: sessionID) == .application(.claudeDesktopSession(sessionID: "session-1")))
    }

    // MARK: - Helpers

    private static var nowMillis: Double { 1_783_000_000_000 }

    private static func makeRegistryDir(entries: [(String, [String: Any])]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-resolver-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, fields) in entries {
            let data = try JSONSerialization.data(withJSONObject: fields)
            try data.write(to: dir.appendingPathComponent("\(name).json"))
        }
        return dir
    }

    private static func makeResolver(
        registryDir: URL,
        livePIDs: [Int32],
        tty: String?,
        hostCommand: String = "/usr/bin/ssh",
        guiStoreDir: URL? = nil,
        isAppRunning: Bool = false
    ) -> ClaudeTerminalAnchorResolver {
        // Scenarios without a GUI store fixture read a nonexistent temp path (available=false,
        // a deterministic empty store), and do not fall back to the real machine's userData root.
        let guiStoreURL = guiStoreDir
            ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("sv-no-gui-store-\(UUID().uuidString)", isDirectory: true)
        let guiReader = ClaudeCodeGUISessionStoreReader(directoryURL: guiStoreURL)
        // The probe reads the registry / GUI store through snapshot ports (production = the manifest sources' ports;
        // tests = the same fixture readers wrapped, semantically equivalent).
        let registryReader = ClaudeSessionRegistryReader(directoryURL: registryDir)
        return ClaudeTerminalAnchorResolver(
            reachability: ClaudeReachabilityDetector(
                processDetector: ClaudeProcessDetector(runExecutable: { _, _ in
                    livePIDs.map(String.init).joined(separator: "\n")
                }),
                appRunning: MutableAppRunning(isAppRunning),
                registrySnapshot: { [registryReader] in registryReader.readEntries() },
                guiSnapshot: { [guiReader] in guiReader.readSessions() },
                processStartTime: { _ in nil }
            ),
            ttyForPID: { _ in tty },
            detector: CodexCLIWindowDetector(runShell: { _, args in
                args.contains("command=") ? hostCommand : "1234"
            })
        )
    }

    private static func makeStoreDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-resolver-gui-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeGuiEntry(root: URL, cliSessionId: String, cwd: String?) throws {
        let orgDir = root.appendingPathComponent("a", isDirectory: true)
            .appendingPathComponent("o", isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        var fields: [String: Any] = ["cliSessionId": cliSessionId, "isArchived": false]
        if let cwd { fields["cwd"] = cwd }
        let data = try JSONSerialization.data(withJSONObject: fields)
        try data.write(to: orgDir.appendingPathComponent("local_\(cliSessionId).json"))
    }
}
