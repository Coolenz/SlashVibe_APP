import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `ClaudeSessionRegistryReader`: defensive parsing of `~/.claude/sessions/<pid>.json`.
/// Three-state availability — directory missing / all entries broken → unavailable; directory present (including empty) → available.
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
        let entries = snapshot.entries
        let available = snapshot.available

        #expect(available)
        #expect(entries.count == 1)
        #expect(entries.first?.pid == 50545)
        #expect(entries.first?.productSessionID == "aaaa-1")
        #expect(entries.first?.entrypoint == "cli")
        #expect(entries.first?.kind == "interactive")
        #expect(entries.first?.version == "2.1.308")
        #expect(entries.first?.startedAt == now)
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
        let entries = snapshot.entries
        let available = snapshot.available

        #expect(available)
        #expect(entries.map(\.pid) == [1234])
    }

    @Test
    func missingPidFallsBackToFilename() throws {
        let dir = try Self.makeDir()
        try Self.write(dir: dir, name: "4242.json", content: """
        {"sessionId":"fallback-pid"}
        """)

        let snapshot = Self.reader(dir).readEntries()
        let entries = snapshot.entries
        let available = snapshot.available

        #expect(available)
        #expect(entries.first?.pid == 4242)
        #expect(entries.first?.startedAt == nil)
    }

    // MARK: - Three-state availability

    @Test
    func missingDirectoryReportsUnavailable() throws {
        let dir = try Self.makeDir().appendingPathComponent("does-not-exist")

        let snapshot = Self.reader(dir).readEntries()
        let entries = snapshot.entries
        let available = snapshot.available

        #expect(!available)
        #expect(entries.isEmpty)
    }

    @Test
    func emptyDirectoryReportsAvailableWithNoEntries() throws {
        let dir = try Self.makeDir()

        let snapshot = Self.reader(dir).readEntries()
        let entries = snapshot.entries
        let available = snapshot.available

        #expect(available)
        #expect(entries.isEmpty)
    }

    @Test
    func allEntriesCorruptReportsUnavailable() throws {
        let dir = try Self.makeDir()
        try Self.write(dir: dir, name: "1.json", content: "{broken")
        try Self.write(dir: dir, name: "2.json", content: "[]")

        let snapshot = Self.reader(dir).readEntries()
        let entries = snapshot.entries
        let available = snapshot.available

        #expect(!available)
        #expect(entries.isEmpty)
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
