import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeApplication
import Testing

// MARK: - Two stubs

private final class CacheDouble: DeviceFirmwareVersionCacheStore, @unchecked Sendable {
    private let lock = NSLock()
    private var initial: DeviceFirmwareVersionRecord?
    private(set) var stored: [DeviceFirmwareVersionRecord] = []

    init(initial: DeviceFirmwareVersionRecord? = nil) {
        self.initial = initial
    }

    func load() -> DeviceFirmwareVersionRecord? {
        lock.lock()
        defer { lock.unlock() }
        return initial
    }

    func store(_ record: DeviceFirmwareVersionRecord) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(record)
    }
}

private actor ScreenVersionDouble {
    private(set) var calls = 0
    private var error: (any Error)?
    private var version = "1.2.0"

    func fail(with error: any Error) { self.error = error }
    func setVersion(_ version: String) { self.version = version }

    nonisolated func closure() -> @Sendable () async throws -> String {
        { try await self.read() }
    }

    private func read() throws -> String {
        calls += 1
        if let error { throw error }
        return version
    }
}

private actor MicStatusDouble {
    private(set) var calls: [DeviceFirmwareTarget] = []
    private var errors: [DeviceFirmwareTarget: any Error] = [:]
    private var revisions: [DeviceFirmwareTarget: UInt32] = [.tx: 0x01020304, .rx: 0x01000037]

    func fail(_ target: DeviceFirmwareTarget, with error: any Error) { errors[target] = error }
    func setRevision(_ target: DeviceFirmwareTarget, _ revision: UInt32) { revisions[target] = revision }

    nonisolated func closure() -> @Sendable (DeviceFirmwareTarget) async throws -> MicFirmwareObservation {
        { target in try await self.status(target: target) }
    }

    private func status(target: DeviceFirmwareTarget) throws -> MicFirmwareObservation {
        calls.append(target)
        if let error = errors[target] { throw error }
        return MicFirmwareObservation(
            state: 0, detail: 0, nextOffset: 0, maximumChunkSize: 192, revision: revisions[target] ?? 0)
    }
}

private actor ControllerDouble {
    private(set) var calls = 0
    private var observation = ControllerUSBObservation(connected: true, protocolReady: true)
    /// Returns not-ready for the first n times, simulating the enumeration process of the P4 USB Host lazy start.
    private var notReadyFor = 0

    func set(connected: Bool, protocolReady: Bool) { observation = .init(connected: connected, protocolReady: protocolReady) }
    func becomeReadyAfter(_ calls: Int) { notReadyFor = calls }

    nonisolated func closure() -> @Sendable () async throws -> ControllerUSBObservation {
        { try await self.check() }
    }

    private func check() -> ControllerUSBObservation {
        calls += 1
        if notReadyFor > 0 { notReadyFor -= 1; return .init(connected: false, protocolReady: false) }
        return observation
    }
}

// MARK: - Suite

@Suite
struct DeviceFirmwareVersionReadoutTests {
    private func makeReadout(screen: ScreenVersionDouble = ScreenVersionDouble(),
                             mic: MicStatusDouble = MicStatusDouble(),
                             controller: ControllerDouble = ControllerDouble(),
                             cache: CacheDouble = CacheDouble(),
                             now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1000) })
        -> (readout: DeviceFirmwareVersionReadout, screen: ScreenVersionDouble, mic: MicStatusDouble,
            controller: ControllerDouble, cache: CacheDouble) {
        let readout = DeviceFirmwareVersionReadout(
            screenVersion: screen.closure(), controllerUSB: controller.closure(), micStatus: mic.closure(),
            cache: cache, now: now,
            controllerSettleTimeout: .milliseconds(60), controllerPollInterval: .milliseconds(10))
        return (readout, screen, mic, controller, cache)
    }

    // MARK: P4

    @Test(arguments: [
        ScreenFirmwareDeviceInspectionError.deviceNotReady,
        .bindingChanged,
        .writeFailed("EIO"),
    ])
    func screenLinkFailureIsOfflineAndSkipsPeripherals(error: ScreenFirmwareDeviceInspectionError) async throws {
        let made = makeReadout()
        await made.screen.fail(with: error)
        let probes = try await made.readout.probeLive()
        #expect(probes == .screenOffline)
        // If the P4 is unreachable, give up entirely: no peripheral probing and no write to the install ledger.
        #expect(await made.screen.calls == 1)
        #expect(await made.mic.calls.isEmpty)
        #expect(await made.controller.calls == 0)
        #expect(made.cache.stored.isEmpty)
    }

    /// If the device does not answer after the binding is ready = online but version unknown, not counted as offline, and peripheral probing continues.
    @Test(arguments: [
        ScreenFirmwareDeviceInspectionError.responseTimeout,
        .maintenanceActive,
    ])
    func screenSilentAfterBindingIsConnectedWithUnknownVersion(error: ScreenFirmwareDeviceInspectionError) async throws {
        let made = makeReadout()
        await made.screen.fail(with: error)
        let probes = try await made.readout.probeLive()
        #expect(probes.p4 == .connected(nil))
        #expect(probes.tx.isConnected && probes.rx.isConnected)
    }

    @Test(arguments: ["not-a-version", "0.3", ""])
    func unreadableP4VersionIsConnectedWithUnknownVersion(version: String) async throws {
        let made = makeReadout()
        await made.screen.setVersion(version)
        let probes = try await made.readout.probeLive()
        #expect(probes.p4 == .connected(nil))
        #expect(await made.mic.calls == [.tx, .rx])
    }

    // MARK: TX

    @Test
    func controllerNotEnumeratedIsNotConnectedWithoutQuery() async throws {
        let made = makeReadout()
        await made.controller.set(connected: false, protocolReady: false)
        let probes = try await made.readout.probeLive()
        #expect(probes.tx == .notConnected)
        #expect(!(await made.mic.calls).contains(.tx))
        // The pivot polled more than once within the settle window
        #expect(await made.controller.calls > 1)
    }

    @Test
    func controllerEnumeratedButProtocolNotReadyIsNotConnected() async throws {
        let made = makeReadout()
        await made.controller.set(connected: true, protocolReady: false)
        let probes = try await made.readout.probeLive()
        #expect(probes.tx == .notConnected)
    }

    /// P4 USB Host lazy start: the first few STATUS calls are not ready, and becoming ready within the settle window counts as present.
    @Test
    func controllerBecomingReadyWithinSettleIsConnected() async throws {
        let made = makeReadout()
        await made.controller.becomeReadyAfter(2)
        let probes = try await made.readout.probeLive()
        #expect(probes.tx == .connected(TXFirmwareVersion(packed: 0x01020304)))
        #expect(await made.controller.calls == 3)
    }

    /// If QUERY fails after being present it only counts as version unknown and does not change the connection verdict (the install path fails explicitly and reports it).
    @Test(arguments: [
        MicFirmwareTransportError.timeout,
        .unavailable("tx ota response timeout"),
        .deviceRejected("state=0x80"),
        .unexpectedResponse("missing ACK"),
    ])
    func controllerPresentButQueryFailingIsUnknownVersion(error: MicFirmwareTransportError) async throws {
        let made = makeReadout()
        await made.mic.fail(.tx, with: error)
        let probes = try await made.readout.probeLive()
        #expect(probes.tx == .connected(nil))
    }

    @Test
    func controllerRevisionZeroIsUnknownVersion() async throws {
        let made = makeReadout()
        await made.mic.setRevision(.tx, 0)
        let probes = try await made.readout.probeLive()
        #expect(probes.tx == .connected(nil))
    }

    // MARK: RX

    /// RX has no independent presence signal: P4 relay not answering / UART fault / bridge unsupported means not connected.
    @Test(arguments: [
        MicFirmwareTransportError.timeout,
        .unavailable("RX UART send failed"),
        .disconnected("CDC stream ended"),
        .unsupportedCapability,
    ])
    func receiverTransportFailureIsNotConnected(error: MicFirmwareTransportError) async throws {
        let made = makeReadout()
        await made.mic.fail(.rx, with: error)
        let probes = try await made.readout.probeLive()
        #expect(probes.rx == .notConnected)
    }

    @Test(arguments: [MicFirmwareTransportError.deviceRejected("state=0x80"), .unexpectedResponse("missing ACK")])
    func receiverAnsweringOddlyIsConnectedWithUnknownVersion(error: MicFirmwareTransportError) async throws {
        let made = makeReadout()
        await made.mic.fail(.rx, with: error)
        let probes = try await made.readout.probeLive()
        #expect(probes.rx == .connected(nil))
    }

    @Test
    func receiverRevisionZeroIsUnknownVersion() async throws {
        let made = makeReadout()
        await made.mic.setRevision(.rx, 0)
        let probes = try await made.readout.probeLive()
        #expect(probes.rx == .connected(nil))
    }

    // MARK: Local records

    /// Probing only reads the device and does not write the install ledger; the only writer of the ledger is recordInstalled.
    @Test
    func probeLiveDoesNotWriteInstallLedger() async throws {
        let made = makeReadout()
        let probes = try await made.readout.probeLive()
        #expect(probes.p4 == .connected(P4FirmwareVersion(string: "1.2.0")))
        #expect(probes.tx == .connected(TXFirmwareVersion(packed: 0x01020304)))
        #expect(probes.rx == .connected(RXFirmwareVersion(packed: 0x01000037)))
        #expect(made.cache.stored.isEmpty)
        #expect(await made.readout.recordedVersions() == .none)
    }

    @Test
    func recordInstalledOverwritesPlannedTargetsOnly() async {
        let previous = DeviceFirmwareVersionRecord(
            p4: P4FirmwareVersion(string: "1.0.0"),
            tx: TXFirmwareVersion(packed: 0x00010203),
            rx: RXFirmwareVersion(packed: 0x00000001),
            recordedAt: Date(timeIntervalSince1970: 1))
        let cache = CacheDouble(initial: previous)
        let made = makeReadout(cache: cache)
        let plan = DeviceUpdatePlannedTargets(
            p4: P4FirmwareReleaseTarget(version: P4FirmwareVersion(string: "1.2.0")!,
                url: URL(string: "https://download.slashvibe.ai/firmware/p4/p4.bin")!,
                sha256: String(repeating: "a", count: 64), sizeBytes: 10,
                assets: nil, requiresTxVersion: nil),
            tx: nil, rx: nil)
        await made.readout.recordInstalled(plan)
        guard let stored = cache.stored.last else {
            Issue.record("expected cache write")
            return
        }
        #expect(stored.p4 == P4FirmwareVersion(string: "1.2.0"))
        #expect(stored.tx == TXFirmwareVersion(packed: 0x00010203))
        #expect(stored.rx == RXFirmwareVersion(packed: 0x00000001))
    }

    @Test
    func recordedVersionsServesPersistedRecordWithoutDeviceReads() async {
        let previous = DeviceFirmwareVersionRecord(
            p4: P4FirmwareVersion(string: "1.0.0"),
            tx: TXFirmwareVersion(packed: 0x00010203),
            rx: nil, recordedAt: Date(timeIntervalSince1970: 1))
        let made = makeReadout(cache: CacheDouble(initial: previous))
        #expect(await made.readout.recordedVersions() == previous.versions)
        #expect(await made.screen.calls == 0)
        #expect(await made.mic.calls.isEmpty)
    }

    @Test
    func emptyRecordReadsAsAllNil() async {
        let made = makeReadout()
        #expect(await made.readout.recordedVersions() == .none)
    }
}
