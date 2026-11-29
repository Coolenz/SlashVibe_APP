import Foundation
import Darwin
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

@Suite struct ClaudeQuotaCacheTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func persistsOnlyQuotaWindowsAndRestoresUnexpiredValues() throws {
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        try cache.save(snapshot(primaryReset: now.addingTimeInterval(60)))
        let restored = try #require(try cache.load(now: now))
        #expect(restored.primary?.usedPercent == 23)
        #expect(restored.secondary?.usedPercent == 41)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: location)) as? [String: Any])
        #expect(Set(fields.keys) == ["version", "recordedAt", "primary", "secondary"])
        let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func expiredWindowIsNotRestoredOrFabricatedAsZero() throws {
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        try cache.save(snapshot(primaryReset: now.addingTimeInterval(-1)))
        let restored = try #require(try cache.load(now: now))
        #expect(restored.primary == nil)
        #expect(restored.secondary?.usedPercent == 41)
    }

    @Test func desktopCacheRequiresMatchingScopeAndRejectsUnscopedReaders() throws {
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        try cache.save(snapshot(primaryReset: now.addingTimeInterval(60)), desktopScope: "scope-a")
        #expect(try cache.load(now: now, desktopScope: "scope-a")?.primary?.usedPercent == 23)
        #expect(try cache.load(now: now, desktopScope: "scope-b") == nil)
        #expect(try cache.load(now: now) == nil)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: location)) as? [String: Any])
        #expect(fields["version"] as? Int == 2)
        #expect(fields["desktopScope"] as? String == "scope-a")
        #expect(Set(fields.keys) == ["version", "recordedAt", "primary", "secondary", "desktopScope"])
    }

    @Test func corruptOrOversizedCacheIsRejected() throws {
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cache = ClaudeQuotaCache(fileURL: location)
        try Data("{".utf8).write(to: location)
        #expect(throws: (any Error).self) { try cache.load(now: now) }
        try Data(repeating: 32, count: 16_385).write(to: location)
        #expect(throws: (any Error).self) { try cache.load(now: now) }
    }

    @Test func bridgeRestoresAfterRestartAndDeactivatedSourceDoesNotWrite() async throws {
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        let source = ClaudeStatusLineQuotaSource(transport: HookTransport(sockets: [:]), cache: cache)
        await source.activate()
        await source.ingestPayload(payload(), observedAt: Date())
        #expect(FileManager.default.fileExists(atPath: location.path))
        await source.shutdown()

        let restarted = ClaudeStatusLineQuotaSource(transport: HookTransport(sockets: [:]), cache: cache)
        await restarted.activate()
        var iterator = restarted.snapshots.makeAsyncIterator()
        #expect(await iterator.next()?.primary?.usedPercent == 23)
        let persisted = try Data(contentsOf: location)
        await restarted.deactivate()
        #expect(await iterator.next()?.primary == nil)
        await restarted.ingestPayload(payload(), observedAt: Date())
        #expect(try Data(contentsOf: location) == persisted)
        await restarted.activate()
        #expect(await iterator.next()?.primary?.usedPercent == 23)
        await restarted.shutdown()
    }

    @Test func socketEnvelopeReachesCacheAndSurvivesRestart() async throws {
        let directory = URL(fileURLWithPath: "/tmp/svq-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketURL = directory.appendingPathComponent("q.sock")
        let cache = ClaudeQuotaCache(fileURL: directory.appendingPathComponent("q.json"))
        let source = ClaudeStatusLineQuotaSource(
            transport: HookTransport(sockets: [.claudeCode: socketURL]), cache: cache
        )
        await source.activate()
        do {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            try #require(fd >= 0)
            defer { close(fd) }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            _ = socketURL.path.withCString { strncpy(&address.sun_path.0, $0, 103) }
            var connected: Int32 = -1
            for _ in 0..<40 {
                connected = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                if connected == 0 { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(connected == 0)
            let body = try JSONSerialization.jsonObject(with: payload())
            let envelope: [String: Any] = [
                "payload": body,
                "context": ["captured_at": Date().ISO8601Format()],
                "deliveryMode": "fireAndForget"
            ]
            let bytes = try JSONSerialization.data(withJSONObject: envelope) + Data([10])
            let sent = bytes.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
            try #require(sent == bytes.count)
            _ = shutdown(fd, SHUT_WR)
            for _ in 0..<80 {
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent("q.json").path) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let restored = try #require(try cache.load(now: Date()))
            #expect(restored.primary?.usedPercent == 23)
            #expect(restored.secondary?.usedPercent == 41)
            await source.shutdown()
        } catch {
            await source.shutdown()
            throw error
        }
    }

    private func snapshot(primaryReset: Date) -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(
            agentId: "claude-code", observedAt: now,
            primary: AgentQuotaWindow(usedPercent: 23, windowMinutes: 300, resetsAt: primaryReset),
            secondary: AgentQuotaWindow(usedPercent: 41, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(86400))
        )
    }

    private func payload() -> Data {
        let date = Date().timeIntervalSince1970
        return Data("{\"session_id\":\"synthetic\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":23,\"resets_at\":\(date + 3600)},\"seven_day\":{\"used_percentage\":41,\"resets_at\":\(date + 86400)}}}".utf8)
    }

    private func temporaryLocation() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("claude-quota-test-\(UUID())/quota.json")
    }
}
