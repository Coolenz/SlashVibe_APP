import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Persisted shape of the local install records for the three targets. p4/tx/rx = the version last confirmed in effect on this machine
/// (written back on install success, or calibrated when a version is read live); nil = this machine has no record for that target.
public struct DeviceFirmwareVersionRecord: Codable, Sendable, Equatable {
    public var p4: P4FirmwareVersion?
    public var tx: TXFirmwareVersion?
    public var rx: RXFirmwareVersion?
    public var recordedAt: Date

    public init(p4: P4FirmwareVersion? = nil, tx: TXFirmwareVersion? = nil,
                rx: RXFirmwareVersion? = nil, recordedAt: Date) {
        self.p4 = p4
        self.tx = tx
        self.rx = rx
        self.recordedAt = recordedAt
    }

    public var versions: DeviceFirmwareReportedVersions {
        .init(p4: p4, tx: tx, rx: rx)
    }
}

/// Out-of-process persistence port for install records; the concrete adapter is assembled by the composition root.
public protocol DeviceFirmwareVersionCacheStore: Sendable {
    func load() -> DeviceFirmwareVersionRecord?
    func store(_ record: DeviceFirmwareVersionRecord)
}

/// Owner of device probing and local install records.
/// - `probeLive()`: one connection snapshot of the three targets (link present × reported version). All three queries are lightweight
///   maintenance queries (address 2 single frame / address 4 text / address 5 status), which do not build a CDC maintenance session
///   and do not tear down the address 1 display session; probing does not write local records.
/// - `recordedVersions()`: background verdicts only read local records and do not disturb the device.
/// - `recordInstalled()`: after install success, write back only the targets actually installed this time; skipped targets are not written back,
///   so the debt is kept. The install ledger is the only writer besides probing.
public actor DeviceFirmwareVersionReadout {
    private let screenVersion: @Sendable () async throws -> String
    private let controllerUSB: @Sendable () async throws -> ControllerUSBObservation
    private let micStatus: @Sendable (DeviceFirmwareTarget) async throws -> MicFirmwareObservation
    private let cache: any DeviceFirmwareVersionCacheStore
    private let now: @Sendable () -> Date
    private let controllerSettleTimeout: Duration
    private let controllerPollInterval: Duration
    private var record: DeviceFirmwareVersionRecord?

    /// controllerSettleTimeout: P4's USB Host starts lazily, and the controller enumeration begins only at the first STATUS;
    /// this is the hardware time needed for enumeration to stabilize, not waiting for the user to plug in a device.
    public init(
        screenVersion: @escaping @Sendable () async throws -> String,
        controllerUSB: @escaping @Sendable () async throws -> ControllerUSBObservation,
        micStatus: @escaping @Sendable (DeviceFirmwareTarget) async throws -> MicFirmwareObservation,
        cache: any DeviceFirmwareVersionCacheStore,
        now: @escaping @Sendable () -> Date = { Date() },
        controllerSettleTimeout: Duration = .seconds(5),
        controllerPollInterval: Duration = .seconds(1)
    ) {
        self.screenVersion = screenVersion
        self.controllerUSB = controllerUSB
        self.micStatus = micStatus
        self.cache = cache
        self.now = now
        self.controllerSettleTimeout = controllerSettleTimeout
        self.controllerPollInterval = controllerPollInterval
        self.record = cache.load()
    }

    public func recordedVersions() -> DeviceFirmwareReportedVersions {
        record?.versions ?? .none
    }

    /// P4 first: it is the only target directly connected to the Mac, and if it is offline TX/RX are physically unreachable. Any link or version
    /// read failure is folded into the three-state result.
    public func probeLive() async throws -> DeviceFirmwareProbes {
        let p4 = try await probeScreen()
        guard p4.isConnected else { return .screenOffline }
        let tx = try await probeController()
        let rx = try await probeReceiver()
        return DeviceFirmwareProbes(p4: p4, tx: tx, rx: rx)
    }

    /// After install success, write back the target version per the plan — the plan version is the version the workflow verified in effect.
    public func recordInstalled(_ targets: DeviceUpdatePlannedTargets) {
        merge(p4: targets.p4?.version, tx: targets.tx?.version, rx: targets.rx?.version)
    }

    /// HostLink binding not ready / changed / write failed = not connected; after the binding is ready, the device not answering
    /// (responseTimeout) or a maintenance session occupying it = online but version unknown.
    private func probeScreen() async throws -> DeviceFirmwareTargetProbe<P4FirmwareVersion> {
        do {
            let version = try await screenVersion()
            return .connected(P4FirmwareVersion(string: version))
        } catch let error as ScreenFirmwareDeviceInspectionError {
            switch error {
            case .deviceNotReady, .bindingChanged, .writeFailed: return .notConnected
            case .responseTimeout, .maintenanceActive, .inspectionAlreadyInProgress: return .connected(nil)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .connected(nil)
        }
    }

    /// TX presence is reported directly by P4's USB Host (usb_now/enum/state) and is unrelated to OTA QUERY;
    /// poll briefly before enumeration completes. Once present, a QUERY failure only counts as version unknown and does not change the connection verdict.
    private func probeController() async throws -> DeviceFirmwareTargetProbe<TXFirmwareVersion> {
        let deadline = ContinuousClock.now.advanced(by: controllerSettleTimeout)
        var ready = false
        while true {
            do {
                if try await controllerUSB().isReady { ready = true; break }
            } catch is CancellationError {
                throw CancellationError()
            } catch {}
            guard ContinuousClock.now < deadline else { break }
            try await Task.sleep(for: controllerPollInterval)
        }
        guard ready else { return .notConnected }
        return try await probeMicVersion(.tx, make: TXFirmwareVersion.init(packed:), disconnectedIsUnknown: true)
    }

    /// RX has no independent presence signal: P4 relaying "no answer / UART fault / bridging unsupported" means not connected.
    private func probeReceiver() async throws -> DeviceFirmwareTargetProbe<RXFirmwareVersion> {
        try await probeMicVersion(.rx, make: RXFirmwareVersion.init(packed:), disconnectedIsUnknown: false)
    }

    private func probeMicVersion<Version>(
        _ target: DeviceFirmwareTarget,
        make: (UInt32) -> Version?,
        disconnectedIsUnknown: Bool
    ) async throws -> DeviceFirmwareTargetProbe<Version> {
        do {
            let observation = try await micStatus(target)
            guard observation.revision > 0 else { return .connected(nil) }
            return .connected(make(observation.revision))
        } catch let error as MicFirmwareTransportError {
            switch error {
            case .timeout, .unavailable, .disconnected, .unsupportedCapability:
                return disconnectedIsUnknown ? .connected(nil) : .notConnected
            case .deviceRejected, .unexpectedResponse:
                return .connected(nil)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return disconnectedIsUnknown ? .connected(nil) : .notConnected
        }
    }

    private func merge(p4: P4FirmwareVersion?, tx: TXFirmwareVersion?, rx: RXFirmwareVersion?) {
        guard p4 != nil || tx != nil || rx != nil else { return }
        var value = record ?? DeviceFirmwareVersionRecord(recordedAt: now())
        if let p4 { value.p4 = p4 }
        if let tx { value.tx = tx }
        if let rx { value.rx = rx }
        value.recordedAt = now()
        record = value
        cache.store(value)
    }
}
