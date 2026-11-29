import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceClient
@testable import SlashVibeDeviceProtocols

@Suite
struct DeviceRuntimeIPCInitializationSessionTests {
    @Test(arguments: [UInt32(0), 0x01010004, 0x0101006E, 0x01020000, 0xFFFFFFFF])
    func oldOrUnknownVersionCannotClaimCalibration(_ revision: UInt32) {
        #expect(!DeviceRuntimeIPCInitializationSession.capabilities(revision: revision).supportsCombinedInitialization)
    }
    @Test(arguments: ["rx_confirmed", "tx_confirmed", "state", "active", "failure", "bridge_error", "queue_drops", "elapsed_ms", "result"])
    func missingStatusFieldIsRejected(_ field: String) {
        let line = statusLine.split(separator: " ").filter { !$0.hasPrefix(field + "=") }.joined(separator: " ")
        #expect(throws: DeviceInitializationError.invalidResponse) { try DeviceRuntimeIPCInitializationSession.parsePairingStatus(line) }
    }

    @Test func malformedStatusAndQueuedAreNotCompletionEvidence() {
        for line in ["SVDBG:TXUSB PAIR queued=1 result=ESP_OK",
                     statusLine.replacingOccurrences(of: "active=0", with: "active=2"),
                     statusLine.replacingOccurrences(of: "state=COMPLETE", with: "state=FUTURE")] {
            #expect(throws: DeviceInitializationError.invalidResponse) { try DeviceRuntimeIPCInitializationSession.parsePairingStatus(line) }
        }
    }

    @Test(arguments: ["3291", "-1", "1.5", "+30", "", "9999999999999999999999"])
    func malformedRangeEchoIsRejected(_ raw: String) {
        #expect(throws: DeviceInitializationError.invalidResponse) {
            try DeviceRuntimeIPCInitializationSession.parsePairingStatus(statusLine + " requested_hall_range_mv=" + raw)
        }
    }

    @Test func idleBridgeWithNoPriorRequestAcceptsCustomRange() async throws {
        let cdc = InitializationCDCDouble(revision: "0x01010072", echoedRange: 0)
        let session = DeviceRuntimeIPCInitializationSession(cdc: cdc)
        _ = try await session.inspect()
        try await session.preflight()
        try await session.start(hallRange: DeviceHallRange(millivolts: 30), timeout: .seconds(1))
        #expect(await cdc.textCommands.last == "SVDBG:TXUSB PAIR 30")
        await session.release()
    }
    @Test(arguments: [false, true])
    func customRangeRequiresBothTXAndBridgeSupport(_ oldTX: Bool) async throws {
        let cdc = InitializationCDCDouble(revision: oldTX ? "0x01010071" : "0x01010072",
                                          echoedRange: oldTX ? 15 : nil)
        let session = DeviceRuntimeIPCInitializationSession(cdc: cdc)
        _ = try await session.inspect()
        try await session.preflight()
        await #expect(throws: DeviceInitializationError.unsupportedHallRange) {
            try await session.start(hallRange: DeviceHallRange(millivolts: 30), timeout: .seconds(1))
        }
        #expect(await cdc.textCommands.allSatisfy { !$0.hasPrefix("SVDBG:TXUSB PAIR ") })
        await session.release()
    }

    @Test func oneAcceptedStartFollowedByFreshStatusAndRelease() async throws {
        let cdc = InitializationCDCDouble()
        let session = try await DeviceRuntimeIPCInitializationSessionStarter(provider: InitializationCDCStarter(cdc: cdc)).acquire()
        #expect(try await session.inspect().supportsCombinedInitialization)
        try await session.preflight()
        try await session.start(timeout: .seconds(1))
        let status = try await session.poll(timeout: .seconds(1))
        #expect(status.state == .complete)
        #expect(status.queueDrops == 3)
        await #expect(throws: DeviceInitializationError.busy) {
            try await session.start(timeout: .seconds(1))
        }
        await session.release()
        #expect(await cdc.releases == 1)
        #expect(await cdc.textCommands == ["SVDBG:TXUSB STATUS", "SVDBG:TXUSB SHIP_STATUS",
            "SVDBG:TXUSB SHIP_STATUS", "SVDBG:TXUSB PAIR_STATUS",
            "SVDBG:TXUSB SHIP_STATUS", "SVDBG:TXUSB PAIR", "SVDBG:TXUSB PAIR_STATUS"])
    }

    @Test func startResponseTimeoutDoesNotAllowAnotherStart() async throws {
        let cdc = InitializationCDCDouble(ignoreStart: true)
        let session = DeviceRuntimeIPCInitializationSession(cdc: cdc)
        _ = try await session.inspect()
        await #expect(throws: DeviceInitializationError.timeout) {
            try await session.start(timeout: .milliseconds(10))
        }
        await #expect(throws: DeviceInitializationError.busy) {
            try await session.start(timeout: .seconds(1))
        }
        await session.release()
        #expect(await cdc.textCommands.filter { $0 == "SVDBG:TXUSB PAIR" }.count == 1)
        #expect(await cdc.releases == 1)
    }
}

private let statusLine = "SVDBG:TXUSB PAIR_STATUS state=COMPLETE active=0 rx_confirmed=1 tx_confirmed=1 failure=NONE bridge_error=0 queue_drops=3 elapsed_ms=1100 result=ESP_OK"

struct InitializationCDCStarter: FirmwareMaintenanceSessionStarter {
    let cdc: InitializationCDCDouble
    func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession { cdc }
}

actor InitializationCDCDouble: FirmwareMaintenanceSession {
    nonisolated let events: AsyncStream<FirmwareMaintenanceSessionEvent>
    private let continuation: AsyncStream<FirmwareMaintenanceSessionEvent>.Continuation
    private let ignoreStart: Bool
    private let revision: String
    private let echoedRange: Int?
    var textCommands: [String] = []
    var releases = 0

    init(ignoreStart: Bool = false, revision: String = "0x0101006F", echoedRange: Int? = nil) {
        self.revision = revision; self.echoedRange = echoedRange
        let stream = AsyncStream<FirmwareMaintenanceSessionEvent>.makeStream()
        events = stream.stream; continuation = stream.continuation; self.ignoreStart = ignoreStart
    }

    func send(_ request: USBMaintenanceRequest) {
        switch request.operation {
        case .capabilities:
            continuation.yield(.result(.capabilities(for: request, flags: 0x63)))
        case .controllerStatus:
            continuation.yield(.result(.bridge(for: request, state: 0, nextOffset: 0,
                revision: UInt32(revision.dropFirst(2), radix: 16) ?? 0)))
            continuation.yield(.result(.acknowledgement(for: request, argument: 0)))
        default:
            Issue.record("Initialization wrote an unexpected firmware request")
        }
    }

    func send(debugCommand text: String) {
        textCommands.append(text)
        if text == "SVDBG:TXUSB SHIP_STATUS" {
            continuation.yield(.line("SVDBG:TXUSB usage=TXUSB STATUS|QUERY")); return
        }
        if text == "SVDBG:TXUSB STATUS" {
            continuation.yield(.line("SVDBG:TXUSB state=READY usb_now=1 enum=1 protocol=1"))
        } else if text == "SVDBG:TXUSB PAIR_STATUS" {
            // Preflight deliberately sees an old COMPLETE; only a new post-start query counts.
            let base = echoedRange == 0 ? statusLine.replacingOccurrences(of: "state=COMPLETE", with: "state=IDLE") : statusLine
            let echo = echoedRange.map { " requested_hall_range_mv=\($0)" } ?? ""
            continuation.yield(.line(base + echo))
        } else if (text == "SVDBG:TXUSB PAIR" || text.hasPrefix("SVDBG:TXUSB PAIR ")), !ignoreStart {
            continuation.yield(.line("SVDBG:TXUSB PAIR queued=1 result=ESP_OK"))
        }
    }
    func release() { releases += 1; continuation.finish() }
}
