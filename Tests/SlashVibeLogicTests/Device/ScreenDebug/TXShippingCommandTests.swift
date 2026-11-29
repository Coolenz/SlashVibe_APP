import Foundation
import SlashVibeDomain
@testable import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceClient

@Suite
struct TXShippingCommandTests {
    @Test func timeoutDoesNotResendARMAndReleasesSession() async {
        let cdc = ShippingCDCFixture(command: .arm, fails: true)
        await #expect(throws: TXShippingError.timeout) {
            try await TXShippingCommandClient(session: cdc.session).perform(.arm)
        }
        #expect(await cdc.mutations == 1)
        #expect(await cdc.releases == 1)
    }

    @Test func passiveStatusDoesNotEnqueueAnyShippingOperation() async throws {
        let cdc = ShippingCDCFixture(command: .status)
        let status = try await TXShippingCommandClient(session: cdc.session).perform(.status)
        #expect(status.outcome == 0)
        #expect(!status.confirmed)
        #expect(await cdc.mutations == 0)
    }

    @Test func mismatchedOperationCannotConfirmARM() async {
        let cdc = ShippingCDCFixture(command: .arm, wrongOperation: true)
        await #expect(throws: TXShippingError.invalidResponse) {
            try await TXShippingCommandClient(session: cdc.session).perform(.arm)
        }
        #expect(await cdc.mutations == 1)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func shippingGuardPreventsOTAQueryWithoutChangingTXState(_ target: DeviceFirmwareTarget) async throws {
        let cdc = ShippingCDCFixture(command: .status, guarded: true)
        let session = MicFirmwareMaintenanceSession(cdc: cdc.session, target: target)
        try await session.negotiate()
        await #expect(throws: TXShippingError.self) { try await session.query() }
        #expect(await cdc.otaQueries == 0)
        #expect(await cdc.mutations == 0)
        await session.release()
    }

    @Test func shippingGuardPreventsPairingBeforePAIRCommand() async throws {
        let cdc = ShippingCDCFixture(command: .status, guarded: true)
        let session = DeviceRuntimeIPCInitializationSession(cdc: cdc.session)
        await #expect(throws: (any Error).self) { try await session.inspect() }
        #expect(await cdc.pairStarts == 0)
        await session.release()
    }

    @Test func rejectsQueuedOrMalformedStatusAsConfirmation() {
        let valid = "SVDBG:TXUSB SHIP_STATUS pending=0 confirmed=1 op=1 outcome=3 state=1 result=0 guarded=1 generation=2"
        for line in [
            "SVDBG:TXUSB SHIP queued=1 op=1 result=ESP_OK confirmed=0",
            valid.replacingOccurrences(of: "state=1", with: "state=9"),
            valid.replacingOccurrences(of: "outcome=3", with: "outcome=2"),
            valid.replacingOccurrences(of: "result=0", with: "result=4"),
            valid + " generation=3"
        ] {
            #expect(throws: TXShippingError.invalidResponse) { try TXShippingResponseParser.parse(line) }
        }
    }
}

/// Answers per the firmware's `SVDBG:TXUSB` text and the bridge status; the shipping gate is reported in SHIP_STATUS.
private final class ShippingCDCFixture: @unchecked Sendable {
    let session = MaintenanceSessionDouble()
    private let command: TXShippingCommand
    private let fails: Bool
    private let wrongOperation: Bool
    private let guarded: Bool
    private let lock = NSLock()
    private var storedStatusReads = 0
    private var storedMutations = 0
    private var storedPairStarts = 0

    init(command: TXShippingCommand, fails: Bool = false, wrongOperation: Bool = false, guarded: Bool = false) {
        self.command = command
        self.fails = fails
        self.wrongOperation = wrongOperation
        self.guarded = guarded
        session.debugResponder = { [self] text in respond(toDebug: text) }
        session.responder = { [self] request, _ in respond(to: request) }
    }

    var mutations: Int { lock.withLock { storedMutations } }
    var releases: Int { session.releaseCount }
    var otaQueries: Int { session.requestCount(of: .controllerStatus) }
    var pairStarts: Int { lock.withLock { storedPairStarts } }

    private func respond(toDebug text: String) -> [FirmwareMaintenanceSessionEvent] {
        let lines: [String]
        switch text {
        case "SVDBG:TXUSB STATUS":
            lines = ["SVDBG:TXUSB state=READY usb_now=1 enum=1 protocol=1"]
        case "SVDBG:TXUSB SHIP_STATUS":
            let reads = lock.withLock { storedStatusReads += 1; return storedStatusReads }
            let mutations = lock.withLock { storedMutations }
            let op = wrongOperation ? 2 : Int(command.operation ?? 0)
            if mutations == 0 {
                lines = ["SVDBG:TXUSB SHIP_STATUS pending=0 confirmed=0 op=0 outcome=0 state=255 result=255 guarded=\(guarded ? 1 : 0) generation=0"]
            } else if reads == 2 {
                lines = ["SVDBG:TXUSB SHIP_STATUS pending=1 confirmed=0 op=\(op) outcome=2 state=255 result=255 guarded=1 generation=1"]
            } else if fails {
                lines = ["SVDBG:TXUSB SHIP_STATUS pending=0 confirmed=0 op=\(op) outcome=4 state=255 result=255 guarded=1 generation=2"]
            } else {
                let armed = command == .arm
                lines = ["SVDBG:TXUSB SHIP_STATUS pending=0 confirmed=1 op=\(op) outcome=3 state=\(armed ? 1 : 0) result=0 guarded=\(armed ? 1 : 0) generation=2"]
            }
        case let verb where verb.hasPrefix("SVDBG:TXUSB SHIP_"):
            _ = lock.withLock { storedMutations += 1 }
            lines = [
                "SVDBG:TXUSB SHIP confirmed=1 op=\(command.operation ?? 0) outcome=3 state=1 result=0 generation=2 action=REMOVE_FROM_CHARGER",
                "SVDBG:TXUSB SHIP queued=1 op=\(command.operation ?? 0) result=ESP_OK confirmed=0",
            ]
        case let pair where pair == "SVDBG:TXUSB PAIR" || pair.hasPrefix("SVDBG:TXUSB PAIR "):
            _ = lock.withLock { storedPairStarts += 1 }
            lines = []
        default:
            lines = []
        }
        return lines.map { .line($0) }
    }

    private func respond(to request: USBMaintenanceRequest) -> [FirmwareMaintenanceSessionEvent] {
        switch request.operation {
        case .capabilities:
            return [.result(.capabilities(for: request, flags: 0x77))]
        case .controllerStatus, .receiverStatus:
            return [
                .result(.bridge(for: request, state: 0, nextOffset: 0)),
                .result(.acknowledgement(for: request, argument: 0)),
            ]
        default:
            return []
        }
    }
}
