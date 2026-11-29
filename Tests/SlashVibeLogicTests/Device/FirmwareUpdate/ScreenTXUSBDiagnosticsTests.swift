import SlashVibeDeviceProtocols
import Foundation
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDomain
@testable import SlashVibeDeviceClient

@Suite
struct ScreenTXUSBDiagnosticsTests {
    /// STATUS is framed separately twice, leaving enumeration time between them; no newline within a frame.
    @Test func returnsEvidenceAndReleasesCDCWithoutFlashing() async throws {
        let session = MaintenanceSessionDouble()
        session.debugResponder = { command in
            var events: [FirmwareMaintenanceSessionEvent] = [.line("SVDBG:TXUSB state=READY cdc=1 protocol=1")]
            if command.contains("TEST") {
                events.append(.line("SVDBG:TXUSB TEST result=PASS_PROTOCOL cdc=1 protocol=1"))
            }
            return events
        }
        let lines = try await ScreenTXUSBDiagnostics.query(provider: session, settleNanoseconds: 0)
        #expect(lines.last == "SVDBG:TXUSB TEST result=PASS_PROTOCOL cdc=1 protocol=1")
        #expect(session.releaseCount == 1)
        #expect(session.requests.isEmpty)
    }

    /// Both timeout and disconnect must return the CDC session, or the device stays in maintenance mode.
    @Test(arguments: ["timeout", "disconnect"])
    func failureStillReleasesCDC(mode: String) async {
        let session = MaintenanceSessionDouble()
        if mode == "disconnect" {
            session.debugResponder = { _ in [.disconnected(reason: "unplugged")] }
        }
        await #expect(throws: ScreenTXUSBDiagnostics.QueryError.self) {
            try await ScreenTXUSBDiagnostics.query(
                provider: session,
                settleNanoseconds: 0,
                timeoutNanoseconds: mode == "timeout" ? 1_000_000 : 2_000_000_000
            )
        }
        #expect(session.releaseCount == 1)
    }
}
