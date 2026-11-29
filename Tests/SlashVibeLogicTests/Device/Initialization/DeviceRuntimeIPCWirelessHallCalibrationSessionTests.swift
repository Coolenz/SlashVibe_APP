import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceClient

@Suite
struct DeviceRuntimeIPCWirelessHallCalibrationSessionTests {
    @Test func wirelessRequestsNeverInspectTXUSBOrPair() async throws {
        let cdc = HallCDCDouble()
        let session = DeviceRuntimeIPCWirelessHallCalibrationSession(cdc: cdc)
        for operation in [WirelessHallOperation.query, .start, .query, .cancel] {
            #expect(try await session.request(operation, timeout: .seconds(1)).state == .ready)
        }
        await session.release()
        #expect(await cdc.commands == ["SVDBG:HALL QUERY", "SVDBG:HALL START", "SVDBG:HALL QUERY", "SVDBG:HALL CANCEL"])
        #expect(await cdc.releases == 1)
    }
    @Test(
        arguments: ["transaction", "state", "result", "position", "calibrated", "sample_valid"],
        [true, false]
    )
    func invalidOrMissingFieldCannotConfirmCalibration(key: String, dropField: Bool) {
        let invalidValues = [
            "transaction": "transaction=0",
            "state": "state=6",
            "result": "result=8",
            "position": "position=3",
            "calibrated": "calibrated=2",
            "sample_valid": "sample_valid=2",
        ]
        let line: String
        if dropField {
            line = hallReply.split(separator: " ")
                .filter { !$0.hasPrefix(key + "=") }
                .joined(separator: " ")
        } else {
            let replacement = invalidValues[key]!
            line = hallReply.split(separator: " ").map {
                $0.hasPrefix(key + "=") ? replacement : String($0)
            }.joined(separator: " ")
        }
        #expect(throws: WirelessHallCalibrationError.invalidResponse) {
            try DeviceRuntimeIPCWirelessHallCalibrationSession.parse(line, operation: .query)
        }
    }

    @Test func timeoutDoesNotResendOrReuseUncertainSession() async throws {
        let cdc = HallCDCDouble(respond: false)
        let session = DeviceRuntimeIPCWirelessHallCalibrationSession(cdc: cdc)
        await #expect(throws: WirelessHallCalibrationError.timeout) { try await session.request(.start, timeout: .milliseconds(5)) }
        await #expect(throws: WirelessHallCalibrationError.busy) { try await session.request(.start, timeout: .seconds(1)) }
        await session.release()
        #expect(await cdc.commands.count == 1)
        #expect(await cdc.releases == 1)
    }
    @Test func oldP4UnknownReportsUnsupportedAndTransportErrorsAreNotSnapshots() async throws {
        let cdc = HallCDCDouble(unsupported: true)
        let session = DeviceRuntimeIPCWirelessHallCalibrationSession(cdc: cdc)
        await #expect(throws: WirelessHallCalibrationError.unsupported) { try await session.request(.query, timeout: .seconds(1)) }
        await session.release()

        // A transport fault is not a snapshot: report the timeout explicitly, do not forge a reading.
        #expect(throws: WirelessHallCalibrationError.timeout) {
            try DeviceRuntimeIPCWirelessHallCalibrationSession.parse(
                "SVDBG:HALL op=QUERY transport=ESP_ERR_TIMEOUT", operation: .query)
        }
    }
}
private let hallReply = "SVDBG:HALL op=QUERY transport=ESP_OK transaction=1 result=0 state=4 calibrated=1 sample_valid=1 position=2"
actor HallCDCDouble: FirmwareMaintenanceSession {
    nonisolated let events: AsyncStream<FirmwareMaintenanceSessionEvent>
    let continuation: AsyncStream<FirmwareMaintenanceSessionEvent>.Continuation
    let unsupported: Bool
    let respond: Bool
    let repeatTransaction: Bool
    var commands: [String] = []
    var releases = 0
    init(respond: Bool = true, repeatTransaction: Bool = false, unsupported: Bool = false) {
        self.unsupported = unsupported
        self.respond = respond; self.repeatTransaction = repeatTransaction
        let stream = AsyncStream<FirmwareMaintenanceSessionEvent>.makeStream()
        events = stream.stream; continuation = stream.continuation
    }
    func send(_ request: USBMaintenanceRequest) {
        Issue.record("Hall calibration must not send maintenance requests")
    }
    func send(debugCommand command: String) {
        commands.append(command)
        guard respond else { return }
        if unsupported { continuation.yield(.line("SVDBG:UNKNOWN HALL QUERY")); return }
        let op = command.split(separator: " ").last!
        continuation.yield(.line(hallReply.replacingOccurrences(of: "op=QUERY", with: "op=\(op)")
            .replacingOccurrences(of: "transaction=1", with: "transaction=\(repeatTransaction ? 1 : commands.count)")))
    }
    func release() { releases += 1; continuation.finish() }
}
