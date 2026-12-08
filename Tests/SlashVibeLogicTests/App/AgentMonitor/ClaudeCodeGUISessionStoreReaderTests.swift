import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `ClaudeCodeGUISessionStoreReader`: defensive reading of the Claude desktop app GUI Code list
/// (`claude-code-sessions/<account>/<org>/local_*.json`).
/// Real-shape field names: `cliSessionId` (transcript file name stem),
/// `sessionId` (local id), `title`, `cwd`, `isArchived`.
@Suite struct ClaudeCodeGUISessionStoreReaderTests {

    @Test
    func parsesRealShapedEntriesAcrossTwoLevels() throws {
        let root = try makeStoreDir()
        // Two levels of subdirectories (account/org) each hold one real-shape file + one non-local_ file.
        try writeEntry(
            root: root, account: "a8da4913", org: "00000000-0000-4000-8000-000000000001",
            name: "local_4634a63e.json",
            fields: [
                "sessionId": "local_4634a63e-4c1b-478a-8124-f01628748dad",
                "cliSessionId": "538a40a7-91a3-417a-9520-9c73070437b1",
                "title": "New code area",
                "titleSource": "auto",
                "cwd": "/Users/user/Projects/co-co-tool-master",
                "completedTurns": 1,
                "isArchived": false,
            ])
        try writeEntry(
            root: root, account: "a8da4913", org: "00000000-0000-4000-8000-000000000001",
            name: "local_c5751613.json",
            fields: [
                "sessionId": "local_c5751613-c392-4740-afcc-3bd220062f3b",
                "cliSessionId": "d4393289-c46a-43b2-80ca-2aeb2f75ae15",
                "title": "Session greeting",
                "cwd": "/p",
                "isArchived": false,
            ])

        let snapshot = ClaudeCodeGUISessionStoreReader(directoryURL: root).readSessions()

        #expect(snapshot.value?.count == 2)
        let first = snapshot.value?.first { $0.cliSessionID == "538a40a7-91a3-417a-9520-9c73070437b1" }
        #expect(first?.title == "New code area")
        #expect(first?.cwd == "/Users/user/Projects/co-co-tool-master")
        #expect(first?.sessionID == "local_4634a63e-4c1b-478a-8124-f01628748dad")
        #expect(first?.isArchived == false)
    }

    @Test
    func archivedSessionsAreExcluded() throws {
        let root = try makeStoreDir()
        try writeEntry(
            root: root, account: "a", org: "o",
            name: "local_active.json",
            fields: ["cliSessionId": "active-session", "title": "a", "isArchived": false])
        try writeEntry(
            root: root, account: "a", org: "o",
            name: "local_archived.json",
            fields: ["cliSessionId": "archived-session", "title": "b", "isArchived": true])

        let snapshot = ClaudeCodeGUISessionStoreReader(directoryURL: root).readSessions()

        #expect(snapshot.value?.map(\.cliSessionID) == ["active-session"])
    }

    @Test
    func missingDirectoryIsReportedMissing() {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sv-no-such-gui-\(UUID().uuidString.prefix(6))", isDirectory: true)

        #expect(ClaudeCodeGUISessionStoreReader(directoryURL: root).readSessions() == .missing)
    }

    @Test
    func unreadableDirectoryIsReportedUnreadable() throws {
        let root = try makeStoreDir()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }

        guard case .unreadable(let reason) = ClaudeCodeGUISessionStoreReader(directoryURL: root).readSessions() else {
            Issue.record("a list directory that is there and cannot be listed is unreadable")
            return
        }
        #expect(reason.contains("directory not listed"))
    }

    @Test
    func malformedAndNonLocalFilesAreSkipped() throws {
        let root = try makeStoreDir()
        let orgDir = root.appendingPathComponent("a", isDirectory: true).appendingPathComponent("o", isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        // Non-local_ prefix: ignored (CoWork list files also have the local_ prefix but live in the
        // local-agent-mode-sessions/ sandbox, and this reader's root is pinned not to cover it — path
        // isolation is the CoWork exclusion.
        try Data("{}".utf8).write(to: orgDir.appendingPathComponent("session_other.json"))
        // Garbage JSON: a single parse failure drops only that entry.
        try Data("not json".utf8).write(to: orgDir.appendingPathComponent("local_bad.json"))
        // Missing attribution key cliSessionId: a junk entry.
        try writeEntry(
            root: root, account: "a", org: "o",
            name: "local_nokey.json",
            fields: ["title": "no cliSessionId"])

        let snapshot = ClaudeCodeGUISessionStoreReader(directoryURL: root).readSessions()

        // Garbage JSON and a junk entry are dropped one by one; the read itself succeeded.
        #expect(snapshot == .read([]))
    }

    @Test
    func emptyStoreDirectoryIsRead() throws {
        let root = try makeStoreDir()
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("a", isDirectory: true).appendingPathComponent("o", isDirectory: true),
            withIntermediateDirectories: true)

        #expect(ClaudeCodeGUISessionStoreReader(directoryURL: root).readSessions() == .read([]))
    }

    // MARK: - Helpers

    private func makeStoreDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-gui-reader-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeEntry(root: URL, account: String, org: String, name: String, fields: [String: Any]) throws {
        let orgDir = root
            .appendingPathComponent(account, isDirectory: true)
            .appendingPathComponent(org, isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: fields)
        try data.write(to: orgDir.appendingPathComponent(name))
    }
}
