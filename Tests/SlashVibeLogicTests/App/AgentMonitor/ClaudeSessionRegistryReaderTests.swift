import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `ClaudeSessionRegistryReader`: defensive parsing of `~/.claude/sessions/<pid>.json`.
/// How a read ended (`AgentRead`): a missing directory is `missing`; entry files that exist and none parses are `unreadable`; a listed
/// directory, empty included, is `read`.
@Suite struct ClaudeSessionRegistryReaderTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - Parsing

    @Test
    func parsesValidEntryWithEpochMillisStartedAt() throws {
        let dir = try Self.makeDir()
        try Self.write(dir: dir, name: "50545.json", content: """
        {"pid":50545,"sessionId":"aaaa-1","cwd":"/tmp/x","startedAt":\(Self.nowMillis),\
        "kind":"interactive","entrypoint":"cli","version":"2.1.308"}
        """)

        let snapshot = Self.reader(dir).readEntries()
        let entries = snapshot.value
        let entry = entries?.first

        #expect(entries?.count == 1)
        #expect(entry?.pid == 50545)
        #expect(entry?.productSessionID == "aaaa-1")
        #expect(entry?.entrypoint == "cli")
        #expect(entry?.kind == "interactive")
        #expect(entry?.version == "2.1.308")
        #expect(entry?.startedAt == now)
    }

    @Test
    func skipsNonPIDFilenamesAndUnparseableFiles() throws {
        let dir = try Self.makeDir()
        try Self.write(dir: dir, name: "1234.json", content: """
        {"pid":1234,"sessionId":"ok-1","entrypoint":"cli","startedAt":\(Self.nowMillis)}
        """)
        try Self.write(dir: dir, name: "readme.json", content: "not a pid filename")
        try Self.write(dir: dir, name: "5678.json", content: "{corrupted json")
        try Self.write(dir: dir, name: "9012.json", content: """
        {"pid":9012,"entrypoint":"cli"}
        """)

        let snapshot = Self.reader(dir).readEntries()

        #expect(snapshot.value?.map(\.pid) == [1234])
    }

    @Test
    func missingPidFallsBackToFilename() throws {
        let dir = try Self.makeDir()
        try Self.write(dir: dir, name: "4242.json", content: """
        {"sessionId":"fallback-pid"}
        """)

        let entry = Self.reader(dir).readEntries().value?.first

        #expect(entry?.pid == 4242)
        #expect(entry?.startedAt == nil)
    }

    // MARK: - How the read ended

    @Test
    func missingDirectoryIsReportedMissing() throws {
        let dir = try Self.makeDir().appendingPathComponent("does-not-exist")

        #expect(Self.reader(dir).readEntries() == .missing)
    }

    @Test
    func emptyDirectoryIsReadWithNoEntries() throws {
        let dir = try Self.makeDir()

        #expect(Self.reader(dir).readEntries() == .read([]))
    }

    @Test
    func allEntriesCorruptIsReportedUnreadable() throws {
        let dir = try Self.makeDir()
        try Self.write(dir: dir, name: "1.json", content: "{broken")
        try Self.write(dir: dir, name: "2.json", content: "[]")

        guard case .unreadable(let reason) = Self.reader(dir).readEntries() else {
            Issue.record("entry files that exist and none parses are unreadable")
            return
        }
        #expect(reason.contains("2 entry files"))
    }

    @Test
    func unreadableDirectoryIsReportedUnreadable() throws {
        let dir = try Self.makeDir()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }

        guard case .unreadable(let reason) = Self.reader(dir).readEntries() else {
            Issue.record("a directory that is there and cannot be listed is unreadable")
            return
        }
        #expect(reason.contains("directory not listed"))
    }

    // MARK: - Helpers

    private static var nowMillis: Int { 1_783_000_000_000 }

    private static func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-registry-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func write(dir: URL, name: String, content: String) throws {
        try Data(content.utf8).write(to: dir.appendingPathComponent(name))
    }

    private static func reader(_ dir: URL) -> ClaudeSessionRegistryReader {
        ClaudeSessionRegistryReader(directoryURL: dir)
    }
}
