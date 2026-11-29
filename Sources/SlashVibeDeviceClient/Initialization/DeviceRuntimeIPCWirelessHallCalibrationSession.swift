import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Acquires the existing App transport; never opens a second serial descriptor.
public struct DeviceRuntimeIPCWirelessHallCalibrationSessionStarter: WirelessHallCalibrationSessionStarter {
    private let provider: any FirmwareMaintenanceSessionStarter
    public init(provider: any FirmwareMaintenanceSessionStarter) { self.provider = provider }
    public func acquire() async throws -> any WirelessHallCalibrationSession {
        do {
            let cdc = try await provider.acquireFirmwareUpdateSession()
            if Task.isCancelled { await cdc.release(); throw CancellationError() }
            return DeviceRuntimeIPCWirelessHallCalibrationSession(cdc: cdc)
        } catch { throw wirelessHallError(error) }
    }
}

actor DeviceRuntimeIPCWirelessHallCalibrationSession: WirelessHallCalibrationSession {
    private let cdc: any FirmwareMaintenanceSession
    private let mailbox = MicFirmwareLineMailbox()
    private var pump: Task<Void, Never>?
    private var requestActive = false
    private var released = false
    private var failed = false
    private var lastTransaction: UInt16?

    init(cdc: any FirmwareMaintenanceSession) { self.cdc = cdc }

    func request(_ operation: WirelessHallOperation, timeout: Duration) async throws -> WirelessHallObservation {
        guard !released, !failed, !requestActive else { throw WirelessHallCalibrationError.busy }
        requestActive = true
        defer { requestActive = false }
        let name = Self.name(operation)
        if pump == nil {
            let events = cdc.events; let mailbox = self.mailbox
            pump = Task {
                for await event in events {
                    switch event {
                    case .line(let line) where line.hasPrefix("SVDBG:HALL ") || line.hasPrefix("SVDBG:UNKNOWN HALL"): await mailbox.yield(line)
                    case .disconnected(let reason): await mailbox.finish(.disconnected(reason)); return
                    default: break
                    }
                }
                await mailbox.finish(.disconnected("CDC stream ended"))
            }
        }
        do {
            try await mailbox.beginRequest()
            let line = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { [cdc, mailbox] in
                    try await cdc.send(debugCommand: "SVDBG:HALL \(Self.command(operation))")
                    while true {
                        let line = try await mailbox.next()
                        if line.hasPrefix("SVDBG:UNKNOWN HALL") { throw WirelessHallCalibrationError.unsupported }
                        if ScreenDebugLineParser.keyValueFields(in: line)?["op"] == name { return line }
                    }
                }
                group.addTask { try await Task.sleep(for: timeout); throw WirelessHallCalibrationError.timeout }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            if operation == .sample && line == "SVDBG:HALL op=SAMPLE transport=ESP_ERR_TIMEOUT" {
                return .init(state: .idle, result: .noSample, calibrated: false, sampleValid: false, position: .unknown)
            }
            let parsed = try Self.parse(line, operation: operation)
            if operation != .sample {
                guard parsed.transaction != lastTransaction else { throw WirelessHallCalibrationError.invalidResponse }
                lastTransaction = parsed.transaction
            }
            return parsed.observation
        } catch {
            // A late line must not be mistaken for another request's response.
            failed = true
            throw wirelessHallError(error)
        }
    }

    func release() async {
        guard !released else { return }
        released = true; pump?.cancel(); pump = nil
        await mailbox.finish(.disconnected("maintenance released"))
        await cdc.release()
    }

    static func name(_ operation: WirelessHallOperation) -> String {
        switch operation {
        case .query: "QUERY"; case .start, .startRange: "START"; case .cancel: "CANCEL"
        case .setRange: "RANGE"; case .stream: "STREAM"; case .led: "LED"; case .sample: "SAMPLE"
        }
    }
    static func command(_ operation: WirelessHallOperation) -> String {
        switch operation {
        case .startRange(let value), .setRange(let value): "\(name(operation)) \(value)"
        case .stream(let enabled), .led(let enabled): "\(name(operation)) \(enabled ? 1 : 0)"
        default: name(operation)
        }
    }

    static func parse(_ line: String, operation: WirelessHallOperation) throws -> (transaction: UInt16, observation: WirelessHallObservation) {
        guard line.hasPrefix("SVDBG:HALL "), let fields = ScreenDebugLineParser.keyValueFields(in: line),
              fields["op"] == name(operation), let transport = fields["transport"] else {
            throw WirelessHallCalibrationError.invalidResponse
        }
        guard transport == "ESP_OK" else {
            switch transport {
            case "ESP_ERR_TIMEOUT": throw WirelessHallCalibrationError.timeout
            case "ESP_ERR_NOT_SUPPORTED": throw WirelessHallCalibrationError.unsupported
            case "ESP_ERR_INVALID_RESPONSE": throw WirelessHallCalibrationError.invalidResponse
            case "ESP_ERR_INVALID_STATE": throw WirelessHallCalibrationError.busy
            default: throw WirelessHallCalibrationError.transport(transport)
            }
        }
        guard let transaction = number(fields["transaction"]).flatMap(UInt16.init(exactly:)), (transaction != 0 || operation == .sample),
              let state = number(fields["state"]).flatMap(UInt8.init(exactly:)).flatMap(WirelessHallObservation.State.init(rawValue:)),
              let result = number(fields["result"]).flatMap(UInt8.init(exactly:)).flatMap(WirelessHallObservation.Result.init(rawValue:)),
              let position = number(fields["position"]).flatMap(UInt8.init(exactly:)).flatMap(WirelessHallObservation.Position.init(rawValue:)),
              let calibrated = flag(fields["calibrated"]), let sampleValid = flag(fields["sample_valid"]) else {
            throw WirelessHallCalibrationError.invalidResponse
        }
        var remote: WirelessHallRemoteReading?
        if fields["version"] == "2" {
            func u16(_ key: String) throws -> UInt16 {
                guard let value = number(fields[key]).flatMap(UInt16.init(exactly:)) else { throw WirelessHallCalibrationError.invalidResponse }
                return value
            }
            func u32(_ key: String) throws -> UInt32 {
                guard let value = number(fields[key]).flatMap(UInt32.init(exactly:)) else { throw WirelessHallCalibrationError.invalidResponse }
                return value
            }
            let flags = try u16("flags")
            // flags redundantly mirror the standalone fields; cross-check to guard against parsing misalignment; any reserved bit appearing invalidates the whole reading.
            let remoteFlags = WirelessHallRemoteReading.Flags.self
            guard flags & remoteFlags.reservedMask == 0,
                  flags & remoteFlags.stateMask == state.rawValue,
                  (flags & remoteFlags.positionMask) >> 5 == position.rawValue,
                  (flags & remoteFlags.baselineValidMask != 0) == calibrated,
                  (flags & remoteFlags.sampleValidMask != 0) == sampleValid,
                  let sequence = try UInt8(exactly: u16("sample_sequence")) else { throw WirelessHallCalibrationError.invalidResponse }
            remote = try .init(flags: flags, normalizedMV: u16("normalized_mv"), baselineMV: u16("baseline_mv"),
                rangeMV: u16("range_mv"), physicalMV: u16("physical_mv"), rawADC: u16("raw_adc"), supplyMV: u16("supply_mv"),
                sampleSequence: sequence, deviceTimeMS: u32("device_time_ms"), receivedMS: u32("received_ms"), ageMS: u32("age_ms"))
        } else if operation != .query && operation != .start && operation != .cancel {
            throw WirelessHallCalibrationError.unsupported
        }
        return (transaction, .init(state: state, result: result, calibrated: calibrated, sampleValid: sampleValid, position: position, remote: remote))
    }
    private static func number(_ text: String?) -> UInt? {
        guard let text, !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt(text)
    }
    private static func flag(_ text: String?) -> Bool? {
        switch text { case "0": false; case "1": true; default: nil }
    }
}

private func wirelessHallError(_ error: any Error) -> any Error {
    if error is WirelessHallCalibrationError || error is CancellationError { return error }
    // The device-side CDCTransportError crosses the wire using the case name as domainTag (DeviceRuntimeIPCGlue "Domain error forwarding")
    if let error = error as? DeviceRuntimeIPCConnectionError,
       case let .ipc(_, tag?, _) = error {
        switch tag {
        case "maintenanceSessionBusy", "runtimeSuspended": return WirelessHallCalibrationError.busy
        default: return WirelessHallCalibrationError.disconnected
        }
    }
    if let error = error as? MicFirmwareTransportError {
        switch error {
        case .timeout: return WirelessHallCalibrationError.timeout
        case .disconnected: return WirelessHallCalibrationError.disconnected
        case .unsupportedCapability: return WirelessHallCalibrationError.unsupported
        case .unexpectedResponse: return WirelessHallCalibrationError.invalidResponse
        default: return WirelessHallCalibrationError.transport(error.localizedDescription)
        }
    }
    return WirelessHallCalibrationError.transport(error.localizedDescription)
}
