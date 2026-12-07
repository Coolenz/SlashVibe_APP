import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Multi-store-root ingress (subscription shape forks; the official `Claude` and custom-3p `Claude-3p` coexist):
/// one owner per candidate root, manifest streams consumed per source; the GUI-only session (no transcript) reverse lookup
/// takes the first hit in root order — a session in root B can still be discovered and get a card when root A has no record of it.
@Suite struct ClaudeTranscriptIngressMultiStoreTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let sessionA = "aaaa0000-0000-0000-0000-000000000001"
    private static let sessionB = "bbbb0000-0000-0000-0000-000000000002"

    @Test
    func guiOnlySessionsFromBothRootsAreDiscovered() async throws {
        let unique = UUID().uuidString.prefix(6)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-multistore-\(unique)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storeA = root.appendingPathComponent("store-a", isDirectory: true)
        let storeB = root.appendingPathComponent("store-b", isDirectory: true)
        let projects = root.appendingPathComponent("projects", isDirectory: true)
        let sessions = root.appendingPathComponent("sessions", isDirectory: true)
        for dir in [storeA, storeB, projects, sessions] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // GUI-only entry: cwd points to a nonexistent project directory, so recordPath cannot be derived.
        try Self.writeGuiEntry(store: storeA, cliSessionID: Self.sessionA)
        try Self.writeGuiEntry(store: storeB, cliSessionID: Self.sessionB)

        let ownerA = ClaudeGUISessionStoreOwner(
            directoryURL: storeA, projectsRootURL: projects)
        let ownerB = ClaudeGUISessionStoreOwner(
            directoryURL: storeB, projectsRootURL: projects)
        let registry = ClaudeSessionRegistryOwner(
            directoryURL: sessions, projectsRootURL: projects, livePIDs: { [] })
        let ingress = ClaudeTranscriptIngress(
            guiManifests: [ownerA, ownerB],
            registryManifest: registry,
            tailPool: FileTailPool(),
            reachability: ReachabilityDetectorStubs.claude(livePIDs: [6001], guiRunning: true),
            clock: { Self.now }
        )
        await ingress.activate()
        await ownerA.activate()
        await ownerB.activate()
        await registry.activate()
        defer {
            Task {
                await ingress.shutdown()
                await ownerA.shutdown()
                await ownerB.shutdown()
                await registry.shutdown()
            }
        }

        let recorder = ClaudeIngressBatchRecorder()
        let consumer = Task {
            for await batch in await ingress.batches {
                await recorder.record(batch)
            }
        }
        defer { consumer.cancel() }

        await ownerA.reconcile()
        await ownerB.reconcile()
        let idA = SessionID(product: .claudeCode, productSessionID: Self.sessionA)
        let idB = SessionID(product: .claudeCode, productSessionID: Self.sessionB)
        let bothDiscovered = await recorder.waitFor { batches in
            let flat = batches.flatMap { $0 }
            return flat.contains { $0.sessionID == idA } && flat.contains { $0.sessionID == idB }
        }
        #expect(bothDiscovered)
    }

    private static func writeGuiEntry(store: URL, cliSessionID: String) throws {
        let orgDir = store.appendingPathComponent("account-uuid", isDirectory: true)
            .appendingPathComponent("org-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        let entry: [String: Any] = [
            "sessionId": "local_\(cliSessionID)",
            "cliSessionId": cliSessionID,
            "cwd": "/tmp/nonexistent-proj",
            "isArchived": false,
            "lastActivityAt": now.timeIntervalSince1970 * 1_000,
        ]
        try Data(JSONSerialization.data(withJSONObject: entry))
            .write(to: orgDir.appendingPathComponent("local_\(cliSessionID).json"))
    }
}
