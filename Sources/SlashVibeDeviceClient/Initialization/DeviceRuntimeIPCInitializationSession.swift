import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct DeviceRuntimeIPCInitializationSessionStarter: DeviceInitializationSessionStarter {
    private let provider: any FirmwareMaintenanceSessionStarter

    public init(provider: any FirmwareMaintenanceSessionStarter) { self.provider = provider }

    public func acquire() async throws -> any DeviceInitializationSession {
        do {
            let cdc = try await provider.acquireFirmwareUpdateSession()
            if Task.isCancelled { await cdc.release(); throw CancellationError() }
            return DeviceRuntimeIPCInitializationSession(cdc: cdc)
        } catch { throw initializationError(error) }
    }
}

actor DeviceRuntimeIPCInitializationSession: DeviceInitializationSession {
    private let session: MicFirmwareMaintenanceSession
    private var capabilities: DeviceInitializationCapabilities?
    private var bridgeSupportsHallRange = false
    private var startAttempted = false
    private var startAccepted = false

    init(cdc: any FirmwareMaintenanceSession) {
        session = MicFirmwareMaintenanceSession(cdc: cdc, target: .tx, commandTimeout: .seconds(3))
    }

    func inspect() async throws -> DeviceInitializationCapabilities {
        do {
            try await session.negotiate()
            let observation = try await session.query()
            guard observation.isRunning else { throw DeviceInitializationError.busy }
            let result = Self.capabilities(revision: observation.revision)
            capabilities = result
            return result
        } catch { throw initializationError(error) }
    }

    static func capabilities(revision: UInt32) -> DeviceInitializationCapabilities {
        // Known release family only. Revision is not a product-ID response.
        let combined = revision & 0xFFFF_FF00 == 0x0101_0000 && revision & 0xFF >= 111
        return .init(txRevision: revision, supportsCombinedInitialization: combined,
                     supportsCustomHallRange: combined && revision & 0xFF >= 114)
    }

    func preflight() async throws {
        try requireSupported()
        try await session.requireNormalShippingState()
        let status = try await readPairingStatus(timeout: .seconds(3))
        bridgeSupportsHallRange = status.requestedHallRangeMillivolts != nil
        guard !status.active else { throw DeviceInitializationError.busy }
        guard status.state != .disabled else { throw DeviceInitializationError.unsupportedDevice }
        guard status.state == .idle || status.state == .complete || status.state == .error else {
            throw DeviceInitializationError.invalidResponse
        }
    }

    func start(hallRange: DeviceHallRange, timeout: Duration) async throws {
        try requireSupported()
        guard !startAttempted else { throw DeviceInitializationError.busy }
        guard hallRange == .default || (capabilities?.supportsCustomHallRange == true && bridgeSupportsHallRange) else {
            throw DeviceInitializationError.unsupportedHallRange
        }
        try await session.requireNormalShippingState()
        startAttempted = true
        do {
            let command = hallRange == .default ? "SVDBG:TXUSB PAIR" : "SVDBG:TXUSB PAIR \(hallRange.millivolts)"
            let line = try await session.exchangeMaintenance(command, prefix: "SVDBG:TXUSB PAIR ", timeout: timeout)
            guard let fields = ScreenDebugLineParser.keyValueFields(in: line),
                  let queued = fields["queued"], ["0", "1"].contains(queued), let result = fields["result"] else {
                throw DeviceInitializationError.invalidResponse
            }
            guard queued == "1", result == "ESP_OK" else { throw DeviceInitializationError.rejected(result) }
            startAccepted = true
        } catch { throw initializationError(error) }
    }

    func poll(timeout: Duration) async throws -> DevicePairingStatus {
        try requireSupported()
        guard startAccepted else { throw DeviceInitializationError.invalidResponse }
        return try await readPairingStatus(timeout: timeout)
    }

    func release() async { await session.release() }

    private func requireSupported() throws {
        guard let capabilities else { throw DeviceInitializationError.invalidResponse }
        guard capabilities.supportsCombinedInitialization else {
            throw DeviceInitializationError.unsupportedFirmware(capabilities.txRevision)
        }
    }

    private func readPairingStatus(timeout: Duration) async throws -> DevicePairingStatus {
        do {
            let line = try await session.exchangeMaintenance("SVDBG:TXUSB PAIR_STATUS", prefix: "SVDBG:TXUSB PAIR_STATUS ", timeout: timeout)
            return try Self.parsePairingStatus(line)
        } catch { throw initializationError(error) }
    }

    static func parsePairingStatus(_ line: String) throws -> DevicePairingStatus {
        guard line.hasPrefix("SVDBG:TXUSB PAIR_STATUS "),
              let fields = ScreenDebugLineParser.keyValueFields(in: line),
              let state = fields["state"].flatMap(DevicePairingStatus.State.init(rawValue:)),
              let failure = fields["failure"].flatMap(DevicePairingStatus.Failure.init(rawValue:)),
              let active = flag(fields["active"]), let rx = flag(fields["rx_confirmed"]),
              let tx = flag(fields["tx_confirmed"]),
              let bridgeError = fields["bridge_error"].flatMap(UInt8.init),
              let drops = fields["queue_drops"].flatMap(UInt32.init),
              let elapsed = fields["elapsed_ms"].flatMap(UInt32.init),
              let result = fields["result"], !result.isEmpty else { throw DeviceInitializationError.invalidResponse }
        let requestedRange: Int?
        if let raw = fields["requested_hall_range_mv"] {
            guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(raw), (0...3290).contains(value) else {
                throw DeviceInitializationError.invalidResponse
            }
            requestedRange = value
        } else { requestedRange = nil }
        return .init(state: state, active: active, rxConfirmed: rx, txConfirmed: tx,
                     failure: failure, bridgeError: bridgeError, queueDrops: drops,
                     elapsedMilliseconds: elapsed, result: result, requestedHallRangeMillivolts: requestedRange)
    }

    private static func flag(_ value: String?) -> Bool? {
        switch value { case "0": false; case "1": true; default: nil }
    }
}

private func initializationError(_ error: any Error) -> any Error {
    if error is CancellationError || error is DeviceInitializationError { return error }
    // The device-side CDCTransportError crosses the wire using the case name as domainTag (DeviceRuntimeIPCGlue "Domain error forwarding")
    if let error = error as? DeviceRuntimeIPCConnectionError,
       case let .ipc(_, tag?, _) = error {
        switch tag {
        case "maintenanceSessionBusy", "runtimeSuspended": return DeviceInitializationError.busy
        case "notConnected": return DeviceInitializationError.notConnected
        default: return DeviceInitializationError.disconnected
        }
    }
    if let error = error as? MicFirmwareTransportError {
        switch error {
        case .timeout: return DeviceInitializationError.timeout
        case .disconnected: return DeviceInitializationError.disconnected
        case .unexpectedResponse: return DeviceInitializationError.invalidResponse
        case .deviceRejected(let reason): return DeviceInitializationError.rejected(reason)
        case .unsupportedCapability: return DeviceInitializationError.unsupportedDevice
        case .unavailable(let reason): return DeviceInitializationError.transport(reason)
        }
    }
    return DeviceInitializationError.transport(error.localizedDescription)
}
