import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceClient
@testable import SlashVibeDeviceRuntimeCore

/// An idle link sends no keepalive. The test watches the link for longer than the period the old keepalive used, so the
/// time that passes is part of what it asserts and the suite sits in the integration layer
/// (docs/architecture/testing.md "Placing a test").
@Suite
struct CDCTransportIdleLinkTests {
    @Test
    func aConnectedIdleLinkStaysSilentPastTheOldKeepalivePeriod() async throws {
        let connection = CDCConnectionDouble()
        let factory = CDCConnectionFactory([connection])
        let transport = CDCTransport(
            firmwareInspectionTimeout: .milliseconds(200),
            helloAttemptInterval: .milliseconds(500),
            discoverPaths: { ["/dev/cu.test0"] },
            makeConnection: { _ in factory.next() })
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let written = connection.writtenFrames.count
        try await Task.sleep(for: .milliseconds(1300))

        #expect(connection.writtenFrames.count == written)
        #expect(states.latest { _ in true }?.phase == .ready)
        #expect(!states.contains(phase: .degraded))
    }
}
