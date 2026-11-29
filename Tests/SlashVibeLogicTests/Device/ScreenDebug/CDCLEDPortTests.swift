import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct CDCLEDPortTests {
    @Test func confirmedStateComesBackOnTheReadyConnection() async throws {
        let (transport, serial) = try await readyLEDTransport()
        let request = Task { try await CDCLEDPort(transport: transport).requestLED(enabled: true) }
        try await screenLinkEventually { serial.ledCommands.count == 1 }
        let command = try #require(serial.ledCommands.first)
        #expect(command.hasPrefix("SVDBG:LED 1 "))
        serial.reply(to: command, enabled: true)
        let observed = try await request.value
        #expect(observed.enabled)
        #expect(observed.bindingGeneration == .init(rawValue: 1))
        #expect(serial.openCount == 1)
        #expect(transport.hasCurrentProjectionBinding)
        await transport.stop()
    }

    @Test func timeoutDoesNotRetryAndLateReplyCannotConfirmNextRequest() async throws {
        let (transport, serial) = try await readyLEDTransport(timeout: .milliseconds(100))
        await #expect(throws: ScreenLEDError.timeout) {
            _ = try await transport.requestBoardLED(enabled: true)
        }
        let old = try #require(serial.ledCommands.first)
        let next = Task { try await transport.requestBoardLED(enabled: nil) }
        try await screenLinkEventually { serial.ledCommands.count == 2 }
        let current = serial.ledCommands[1]
        #expect(old.split(separator: " ").last != current.split(separator: " ").last)
        serial.reply(to: old, enabled: true)
        serial.reply(to: current, enabled: false)
        #expect(try await next.value.enabled == false)
        #expect(serial.ledCommands.count == 2)
        await transport.stop()
    }

    @Test func maintenanceRejectsNewCommandsAndInvalidatesPendingRequest() async throws {
        let (transport, serial) = try await readyLEDTransport()
        let pending = Task { try await transport.requestBoardLED(enabled: nil) }
        try await screenLinkEventually { serial.ledCommands.count == 1 }
        let maintenance = try await transport.acquireFirmwareUpdateSession()
        await #expect(throws: ScreenLEDError.disconnected) { _ = try await pending.value }
        await #expect(throws: ScreenLEDError.busy) { _ = try await transport.requestBoardLED(enabled: true) }
        #expect(serial.ledCommands.count == 1)
        await maintenance.release()
        await transport.stop()

        // A disconnect fails in-flight commands instead of leaving them hanging.
        let (disconnectTransport, disconnectSerial) = try await readyLEDTransport()
        let disconnectPending = Task { try await disconnectTransport.requestBoardLED(enabled: false) }
        try await screenLinkEventually { disconnectSerial.ledCommands.count == 1 }
        await disconnectTransport.stop()
        await #expect(throws: ScreenLEDError.disconnected) { _ = try await disconnectPending.value }
    }

    @Test func mismatchedAppliedStateFailsAndOldFirmwareIsUnsupported() async throws {
        let (transport, serial) = try await readyLEDTransport()
        let pending = Task { try await transport.requestBoardLED(enabled: true) }
        try await screenLinkEventually { serial.ledCommands.count == 1 }
        serial.reply(to: serial.ledCommands[0], enabled: false)
        await #expect(throws: ScreenLEDError.invalidResponse) { _ = try await pending.value }
        let query = Task { try await transport.requestBoardLED(enabled: nil) }
        try await screenLinkEventually { serial.ledCommands.count == 2 }
        serial.send(.debug, Data("SVDBG:UNKNOWN LED STATUS 1".utf8))
        await #expect(throws: ScreenLEDError.unsupported) { _ = try await query.value }
        await transport.stop()

        // When the device reports a failure code it must not be returned as success.
        for failureResult in ["ESP_FAIL", "ESP_ERR_INVALID_STATE"] {
            let (failureTransport, failureSerial) = try await readyLEDTransport()
            let failurePending = Task { try await failureTransport.requestBoardLED(enabled: true) }
            try await screenLinkEventually { failureSerial.ledCommands.count == 1 }
            failureSerial.reply(to: failureSerial.ledCommands[0], enabled: true, result: failureResult)
            await #expect(throws: ScreenLEDError.deviceFailure(failureResult)) {
                _ = try await failurePending.value
            }
            await failureTransport.stop()
        }
    }
}

private func readyLEDTransport(timeout: Duration = .seconds(1)) async throws -> (
    CDCTransport, CDCConnectionDouble
) {
    let serial = CDCConnectionDouble()
    let transport = CDCTransport(
        serialPath: "/dev/test-p4-led",
        firmwareInspectionTimeout: timeout,
        discoverPaths: { ["/dev/test-p4-led"] },
        makeConnection: { _ in serial })
    await transport.start()
    try await screenLinkEventually { transport.hasCurrentProjectionBinding }
    return (transport, serial)
}

private extension CDCConnectionDouble {
    /// LED commands written to address 4.
    var ledCommands: [String] {
        bodies(at: .debug)
            .compactMap { String(data: $0, encoding: .utf8) }
            .filter { $0.hasPrefix("SVDBG:LED ") }
    }

    func reply(to command: String, enabled: Bool, result: String = "ESP_OK") {
        let pieces = command.split(separator: " ")
        let operation = pieces[1] == "STATUS" ? "STATUS" : "SET"
        send(.debug, Data(
            "SVDBG:LED op=\(operation) request=\(pieces[2]) result=\(result) supported=1 enabled=\(enabled ? 1 : 0) gpio=44 active_low=1".utf8
        ))
    }
}
