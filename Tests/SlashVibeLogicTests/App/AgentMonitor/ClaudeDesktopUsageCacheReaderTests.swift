import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

@Suite struct ClaudeDesktopUsageCacheReaderTests {
    private let now = Date(timeIntervalSince1970: 1_792_000_000)
    private let organization = "11111111-2222-3333-4444-555555555555"
    private let otherOrganization = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

    @Test func readsCompressedOfficialResponseWithRealResetTimes() throws {
        let compressed = try #require(Data(base64Encoded: "KLUv/SCFrQIAwoQRGICnOkDAnnqpQCFCUc4ypMlb/+56sCFzRtGUwpAESO3b9hEf0ExASVKSnJPm+k6o9bZlH4TRq8WdDlzgdod65hYB7ePBYQQAgBNQY0WYShUcFA=="))
        let entry = try ClaudeDesktopUsageCacheReader.parse(cache(body: compressed, encoding: "zstd"), now: now)
        #expect(entry.snapshot.primary?.usedPercent == 23)
        #expect(entry.snapshot.secondary?.usedPercent == 41)
        #expect(entry.snapshot.primary?.resetsAt != nil)
        #expect(entry.snapshot.primary?.windowMinutes == 300)
    }

    @Test func malformedTruncatedOrWrongOriginIsRejected() throws {
        let valid = cache()
        for bytes in [Data(), valid.prefix(80), valid.dropLast(), cache(host: "example.com"), cache(encoding: "unsupported")] {
            #expect(throws: (any Error).self) { try ClaudeDesktopUsageCacheReader.parse(Data(bytes), now: now) }
        }
        var badCRC = valid
        badCRC[badCRC.count - 16] = 1
        #expect(throws: (any Error).self) { try ClaudeDesktopUsageCacheReader.parse(badCRC, now: now) }
        var badVersion = valid
        badVersion[8] = 99
        #expect(throws: (any Error).self) { try ClaudeDesktopUsageCacheReader.parse(badVersion, now: now) }
    }

    @Test func expiredAndBooleanPercentagesDoNotBecomeZero() throws {
        let payload = Data("""
        {"five_hour":{"utilization":true,"resets_at":"2099-01-01T00:00:00Z"},
         "seven_day":{"utilization":41,"resets_at":"2000-01-01T00:00:00Z"}}
        """.utf8)
        let result = try ClaudeDesktopUsageCacheReader.parse(cache(body: payload), now: now)
        #expect(result.snapshot.primary == nil)
        #expect(result.snapshot.secondary == nil)
    }

    @Test func choosesNewestResponseOnlyWithinLatestOrganization() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("claude-cache-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheDirectory = directory.appendingPathComponent("Cache/Cache_Data")
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try history(organization).write(to: directory.appendingPathComponent("plan-usage-history.json"))
        try cache(percent: 20).write(to: cacheDirectory.appendingPathComponent("0000000000000001_0"))
        try cache(percent: 35, date: "Thu, 01 Oct 2026 00:01:00 GMT")
            .write(to: cacheDirectory.appendingPathComponent("0000000000000002_0"))
        try cache(percent: 90, organization: otherOrganization, date: "Thu, 01 Oct 2026 00:02:00 GMT")
            .write(to: cacheDirectory.appendingPathComponent("0000000000000003_0"))
        let reader = ClaudeDesktopUsageCacheReader(desktopDirectory: directory)
        #expect(try await reader.read().primary?.usedPercent == 35)
        let scope = try #require(try reader.currentScope())
        #expect(scope.count == 64)
        #expect(!scope.contains(organization))
        #expect(try await reader.readObservation().scope == scope)
        try history(otherOrganization).write(to: directory.appendingPathComponent("plan-usage-history.json"))
        #expect(try await reader.read().primary?.usedPercent == 90)
        #expect(try reader.currentScope() != scope)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("plan-usage-history.json"))
        await #expect(throws: (any Error).self) { try await reader.read() }
    }

    @Test func oversizedDirectoryScansNewestEntriesInsteadOfGivingUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("claude-cache-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheDirectory = directory.appendingPathComponent("Cache/Cache_Data")
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try history(organization).write(to: directory.appendingPathComponent("plan-usage-history.json"))
        for index in 0..<ClaudeDesktopUsageCacheReader.maximumCandidates {
            let name = String(format: "%016llx_0", UInt64(index + 1))
            try #require(FileManager.default.createFile(atPath: cacheDirectory.appendingPathComponent(name).path, contents: nil))
        }
        let target = cacheDirectory.appendingPathComponent("ffffffffffffffff_0")
        try cache(percent: 35).write(to: target)
        let reader = ClaudeDesktopUsageCacheReader(desktopDirectory: directory)

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: target.path
        )
        await #expect(throws: (any Error).self) { try await reader.read() }

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(3_600)], ofItemAtPath: target.path
        )
        #expect(try await reader.read().primary?.usedPercent == 35)
    }

    @Test func cachedQuotaIsPublishedThroughExistingSource() async throws {
        let source = ClaudeStatusLineQuotaSource(
            transport: HookTransport(sockets: [:]),
            desktopUsage: ClaudeDesktopUsageCacheReader(read: {
                AgentQuotaSnapshot(agentId: "claude-code", observedAt: Date(), primary: AgentQuotaWindow(usedPercent: 23))
            })
        )
        await source.activate()
        await source.refreshDesktopUsage()
        var iterator = source.snapshots.makeAsyncIterator()
        #expect(await iterator.next()?.primary?.usedPercent == 23)
        await source.shutdown()
    }

    /// Real-device precondition: Claude Desktop is in its official signed-in shape (userData root `Claude`).
    /// The custom-3p shape (`Claude-3p`) produces no claude.ai usage response, so this test has no way to fetch data.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLASHVIBE_TEST_CLAUDE_DESKTOP_CACHE"] == "1"))
    func realDesktopCacheWhenExplicitlyEnabled() async throws {
        let reader = ClaudeDesktopUsageCacheReader(desktopDirectory: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude"))
        let result = try await reader.read()
        #expect(result.primary != nil)
        #expect(result.secondary != nil)
    }

    private func history(_ org: String) -> Data {
        Data("{\"version\":2,\"samples\":[{\"t\":1790000000000,\"org\":\"\(org)\"}]}".utf8)
    }

    private func cache(
        body: Data? = nil, percent: Int = 23, organization: String? = nil, host: String = "claude.ai",
        encoding: String = "identity", date: String = "Thu, 01 Oct 2026 00:00:00 GMT"
    ) -> Data {
        let key = Data("1/0/https://\(host)/api/organizations/\(organization ?? self.organization)/usage".utf8)
        let body = body ?? Data("{\"five_hour\":{\"utilization\":\(percent),\"resets_at\":\"2099-01-01T00:00:00Z\"}}".utf8)
        let headers = Data("HTTP/1.1 200 OK\0date: \(date)\0content-encoding: \(encoding)\0content-type: application/json\0".utf8)
        var result = Data()
        func append(_ number: UInt64, count: Int) {
            for i in 0..<count { result.append(UInt8(truncatingIfNeeded: number >> (8 * i))) }
        }
        append(0xfcfb6d1ba7725c30, count: 8)
        append(5, count: 4); append(UInt64(key.count), count: 4); append(0, count: 8)
        result.append(key); result.append(body)
        append(0xf4fa6f45970d41d8, count: 8); append(0, count: 8); append(0, count: 8)
        result.append(headers)
        append(0xf4fa6f45970d41d8, count: 8); append(0, count: 8); append(UInt64(headers.count), count: 4); append(0, count: 4)
        return result
    }
}
