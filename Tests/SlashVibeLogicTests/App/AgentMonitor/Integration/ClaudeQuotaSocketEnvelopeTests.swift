import Darwin
import Foundation
@testable import SlashVibeInfrastructure
import Testing

/// The quota payload's way in for real: an envelope written to the transport's Unix socket reaches the cache. The socket is the
/// operating system's, so this sits in the integration layer; what the cache keeps and restores is `ClaudeQuotaCacheTests`,
/// in the unit layer.
@Suite struct ClaudeQuotaSocketEnvelopeTests {

    @Test
    func socketEnvelopeReachesCacheAndSurvivesRestart() async throws {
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

    private func payload() -> Data {
        let date = Date().timeIntervalSince1970
        return Data("{\"session_id\":\"synthetic\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":23,\"resets_at\":\(date + 3600)},\"seven_day\":{\"used_percentage\":41,\"resets_at\":\(date + 86400)}}}".utf8)
    }
}
