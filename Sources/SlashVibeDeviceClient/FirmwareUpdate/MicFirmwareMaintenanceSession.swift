import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Owns no serial descriptor: all bytes pass through the application's CDC owner.
public struct MicFirmwareMaintenanceSessionStarter: MicFirmwareSessionStarter {
    private let provider: any FirmwareMaintenanceSessionStarter

    public init(provider: any FirmwareMaintenanceSessionStarter) { self.provider = provider }

    public func acquire(target: DeviceFirmwareTarget) async throws -> any MicFirmwareSession {
        guard target != .p4 else { throw MicFirmwareTransportError.unsupportedCapability }
        let cdc: any FirmwareMaintenanceSession
        do { cdc = try await provider.acquireFirmwareUpdateSession() }
        catch { throw MicFirmwareTransportError.unavailable(error.localizedDescription) }
        let session = MicFirmwareMaintenanceSession(cdc: cdc, target: target)
        do { try await session.negotiate(); return session }
        catch { await session.release(); throw error }
    }
}

/// Host driver for TX, RX firmware upgrade and the unified OTA page: maintenance requests go to address 5, and `SVDBG:TXUSB` text goes to address 4.
/// For requests and replies see `usb-pw-hdlc-v1/wire.md`; firmware: `slashvibe_tx_usb_ota_bridge.c`, `slashvibe_rx_uart_ota_bridge.c`.
actor MicFirmwareMaintenanceSession: MicFirmwareSession {
    private let cdc: any FirmwareMaintenanceSession
    private let target: DeviceFirmwareTarget
    private let lineMailbox = MicFirmwareLineMailbox()
    private let resultMailbox = MaintenanceResultMailbox(
        overflowError: MicFirmwareTransportError.unexpectedResponse("maintenance mailbox overflow"))
    private let commandTimeout: Duration
    private var pump: Task<Void, Never>?
    private var sequence: UInt16 = 0
    private var requestActive = false
    private var writesBlocked = false
    private var endAttempted = false
    private var released = false

    init(cdc: any FirmwareMaintenanceSession, target: DeviceFirmwareTarget, commandTimeout: Duration = .seconds(9)) {
        self.cdc = cdc
        self.target = target
        self.commandTimeout = commandTimeout
    }

    func negotiate() async throws {
        guard pump == nil else { throw MicFirmwareTransportError.unavailable("already negotiated") }
        startEvents()
        let detail = try await exchangeSingle(try makeRequest(.capabilities))
        guard case .capabilities(let capabilities) = detail,
              target == .tx ? capabilities.supportsControllerOTA : capabilities.supportsReceiverOTA,
              capabilities.maximumBlockLength >= 192 else {
            throw MicFirmwareTransportError.unsupportedCapability
        }
        if target == .tx {
            // P4's USB Host maintenance is activated on demand.
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while ContinuousClock.now < deadline {
                try await lineMailbox.beginRequest()
                try await write("SVDBG:TXUSB STATUS")
                let attemptDeadline = min(deadline, ContinuousClock.now.advanced(by: .seconds(1)))
                do {
                    while true {
                        let line = try await nextLine(deadline: attemptDeadline)
                        if line.hasPrefix("SVDBG:TXUSB "),
                           ScreenDebugLineParser.keyValueFields(in: line)?["state"] == "READY" { return }
                    }
                } catch MicFirmwareTransportError.timeout { continue }
            }
            throw MicFirmwareTransportError.timeout
        }
    }

    private func startEvents() {
        guard pump == nil else { return }
        let events = cdc.events
        let lines = lineMailbox
        let results = resultMailbox
        pump = Task {
            for await event in events {
                switch event {
                case .line(let line) where line.hasPrefix("SVDBG:TXUSB"):
                    await lines.yield(line)
                case .result(let result):
                    await results.yield(result)
                case .disconnected(let reason):
                    await lines.finish(.disconnected(reason))
                    await results.finish(MicFirmwareTransportError.disconnected(reason))
                    return
                default: break
                }
            }
            await lines.finish(.disconnected("CDC stream ended"))
            await results.finish(MicFirmwareTransportError.disconnected("CDC stream ended"))
        }
    }

    func readControllerUSB() async throws -> ControllerUSBObservation {
        startEvents()
        try await lineMailbox.beginRequest()
        try await write("SVDBG:TXUSB STATUS")
        let deadline = ContinuousClock.now.advanced(by: commandTimeout)
        while true {
            let line = try await nextLine(deadline: deadline)
            guard line.hasPrefix("SVDBG:TXUSB ") else { continue }
            guard let fields = ScreenDebugLineParser.keyValueFields(in: line) else { throw ControllerUSBCheckError.invalidResponse }
            if fields["start"] == "0" { throw ControllerUSBCheckError.unavailable(line) }
            guard let state = fields["state"] else { continue }
            guard let present = fields["usb_now"], ["0", "1"].contains(present),
                  let enumerated = fields["enum"], ["0", "1"].contains(enumerated),
                  let protocolReady = fields["protocol"], ["0", "1"].contains(protocolReady) else {
                throw ControllerUSBCheckError.invalidResponse
            }
            return .init(connected: present == "1" && enumerated == "1", protocolReady: state == "READY" && protocolReady == "1")
        }
    }

    func showWorkflow(_ state: DeviceFirmwareDisplayState) async throws {
        startEvents()
        let negotiated = try await exchangeSingle(try makeRequest(.capabilities))
        guard case .capabilities(let capabilities) = negotiated, capabilities.supportsWorkflowDisplay else {
            throw DeviceFirmwareDisplayError.unsupported
        }
        let target: UInt8
        switch state.target { case nil: target = 0; case .p4: target = 1; case .tx: target = 2; case .rx: target = 3 }
        let phase = state.phase.rawValue
        let payload = try DeviceOTAUICommand.payload(phase: phase, target: target, ordinal: state.ordinal, total: state.total)
        let reply = try await exchangeSingle(try makeRequest(.workflowDisplay, argument: Int(phase), payload: payload))
        guard case .acknowledgement(let argument, let acceptedLength) = reply,
              argument == phase, Int(acceptedLength) == payload.count else {
            throw MicFirmwareTransportError.unexpectedResponse("OTA page ACK mismatch")
        }
    }

    func query() async throws -> MicFirmwareObservation {
        try await requireNormalShippingState()
        return try await command(.controllerStatus, .receiverStatus)
    }

    /// Text maintenance shares this session's sole event pump and bounded mailbox.
    func exchangeMaintenance(_ command: String, prefix: String, timeout: Duration) async throws -> String {
        startEvents()
        guard !requestActive, !released else { throw MicFirmwareTransportError.unavailable("overlapping maintenance request") }
        requestActive = true
        defer { requestActive = false }
        try await lineMailbox.beginRequest()
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await self.write(command)
                while true {
                    let line = try await self.lineMailbox.next()
                    if line.hasPrefix(prefix) { return line }
                    if line.hasPrefix("SVDBG:TXUSB usage=") {
                        throw MicFirmwareTransportError.unsupportedCapability
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MicFirmwareTransportError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    func begin(image: MicFirmwareArtifact) async throws -> MicFirmwareObservation {
        let allowedProducts = target == .tx ? ["AW366TX", "AC710TX"] : ["AC710RX"]
        let limit = image.metadata.productID == "AW366TX" ? 232 * 1024 : 0xFB000
        guard allowedProducts.contains(image.metadata.productID), !image.contents.isEmpty, image.contents.count <= limit,
              image.metadata.target == target, image.contents.count == image.metadata.byteCount,
              image.metadata.sha256 == SHA256.hash(data: image.contents).map({ String(format: "%02x", $0) }).joined(),
              let crc = image.metadata.crc16, crc == TXRXFirmwareImageInspector.crc16(image.contents),
              let revision = image.metadata.revision, revision != 0 else {
            throw MicFirmwareTransportError.unexpectedResponse("artifact identity mismatch")
        }
        try await requireNormalShippingState()
        var payload = Data([UInt8(truncatingIfNeeded: crc), UInt8(truncatingIfNeeded: crc >> 8)])
        payload.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: revision >> ($0 * 8)) })
        if image.metadata.productID != "AW366TX" {
            guard ["AC710TX", "AC710RX"].contains(image.metadata.productID) else {
                throw MicFirmwareTransportError.unsupportedCapability
            }
            payload.append(contentsOf: image.metadata.productID.utf8)
            payload.append(0)
        }
        return try await command(.controllerBegin, .receiverBegin, argument: image.contents.count, payload: payload, timeout: .seconds(10))
    }

    func writeChunk(offset: Int, data: Data) async throws -> MicFirmwareObservation {
        guard !data.isEmpty, data.count <= 192 else { throw MicFirmwareTransportError.unexpectedResponse("invalid chunk") }
        return try await command(.controllerData, .receiverData, argument: offset, payload: data)
    }

    func end() async throws -> MicFirmwareObservation {
        guard !endAttempted else { throw MicFirmwareTransportError.unavailable("END already attempted") }
        endAttempted = true
        return try await command(.controllerEnd, .receiverEnd, timeout: .seconds(11))
    }

    func abort() async throws -> MicFirmwareObservation {
        guard !endAttempted else { throw MicFirmwareTransportError.unavailable("END outcome unresolved") }
        return try await command(.controllerAbort, .receiverAbort)
    }

    func release() async {
        guard !released else { return }
        released = true
        pump?.cancel()
        pump = nil
        await lineMailbox.finish(.disconnected("maintenance released"))
        await resultMailbox.finish(MicFirmwareTransportError.disconnected("maintenance released"))
        await cdc.release()
    }

    /// One bridged request: zero or more intermediate statuses come back first, and the last status is followed by an ACK or an error.
    /// The ACK's parameter is the offset of the last status, and the data length is the request's data length.
    private func command(_ tx: USBMaintenanceOperation, _ rx: USBMaintenanceOperation,
                         argument: Int = 0, payload: Data = Data(), timeout: Duration? = nil) async throws -> MicFirmwareObservation {
        let operation = target == .tx ? tx : rx
        let isQuery = operation == .controllerStatus || operation == .receiverStatus
        let isAbort = operation == .controllerAbort || operation == .receiverAbort
        guard isQuery || isAbort || !writesBlocked else {
            throw MicFirmwareTransportError.unavailable("previous exchange failed; query before another installation")
        }
        do {
            let request = try makeRequest(operation, argument: argument, payload: payload)
            var statuses: [USBMaintenanceBridgeStatus] = []
            let deadline = ContinuousClock.now.advanced(by: timeout ?? commandTimeout)
            try await beginRequest(request)
            while true {
                let result = try await nextResult(deadline: deadline)
                guard result.answers(request) else { continue }
                switch result.detail {
                case .bridge(let status):
                    statuses.append(status)
                case .acknowledgement(let argument, let acceptedLength):
                    guard let status = statuses.last, status.nextOffset <= 0xFB000,
                          status.maximumChunkLength == 192,
                          argument == status.nextOffset, Int(acceptedLength) == request.payload.count else {
                        throw MicFirmwareTransportError.unexpectedResponse("missing or inconsistent status / ACK")
                    }
                    // A revision of 0 means the device is online but reported no version, and the upper layer treats it as "version unknown".
                    return .init(state: status.state, detail: status.detail, nextOffset: Int(status.nextOffset),
                                 maximumChunkSize: Int(status.maximumChunkLength), revision: status.revision)
                case .rejected(let code, let reason):
                    throw Self.transportError(code: code, reason: reason, statuses: statuses)
                default:
                    throw MicFirmwareTransportError.unexpectedResponse("unexpected result for operation 0x\(String(operation.rawValue, radix: 16))")
                }
            }
        } catch {
            if !isQuery { writesBlocked = true }
            throw error
        }
    }

    /// A request with only one reply (capability query, OTA page).
    private func exchangeSingle(_ request: USBMaintenanceRequest) async throws -> USBMaintenanceResultDetail {
        try await beginRequest(request)
        let deadline = ContinuousClock.now.advanced(by: commandTimeout)
        while true {
            let result = try await nextResult(deadline: deadline)
            guard result.answers(request) else { continue }
            switch result.detail {
            case .rejected(let code, let reason):
                throw Self.transportError(code: code, reason: reason, statuses: [])
            case .acknowledgement, .capabilities, .bridge, .screenStatus, .screenDone, .resources:
                return result.detail
            }
        }
    }

    /// Routing of device rejections: a bridge timeout is a timeout; TX's USB host not up or RX's UART unable to send is unavailable;
    /// anything else is the device's explicit rejection of this request, carrying the status it gave.
    private static func transportError(
        code: UInt32, reason: String, statuses: [USBMaintenanceBridgeStatus]
    ) -> MicFirmwareTransportError {
        if code == USBMaintenanceESPError.timeout || reason.contains("tx ota response timeout")
            || reason.contains("RX response timeout") {
            return .timeout
        }
        let description = "\(USBMaintenanceESPError.name(code)): \(reason)"
        if reason.contains("RX UART send failed") || reason.contains("RX status queue or UART fault")
            || reason.contains("tx usb not ready") {
            return .unavailable(description)
        }
        return .deviceRejected((statuses.map(\.description) + [description]).joined(separator: "; "))
    }

    private func beginRequest(_ request: USBMaintenanceRequest) async throws {
        guard !requestActive, !released else {
            throw MicFirmwareTransportError.unavailable("invalid or overlapping maintenance request")
        }
        requestActive = true
        defer { requestActive = false }
        try await resultMailbox.beginRequest()
        try await send(request)
    }

    private func makeRequest(
        _ operation: USBMaintenanceOperation, argument: Int = 0, payload: Data = Data()
    ) throws -> USBMaintenanceRequest {
        guard let value = UInt32(exactly: argument) else {
            throw MicFirmwareTransportError.unavailable("invalid or overlapping maintenance request")
        }
        sequence = Self.nextSequence(after: sequence)
        return try USBMaintenanceRequest(operation: operation, sequence: sequence, argument: value, payload: payload)
    }

    private func send(_ request: USBMaintenanceRequest) async throws {
        do { try await cdc.send(request) }
        catch { throw MicFirmwareTransportError.disconnected(error.localizedDescription) }
    }

    private func write(_ command: String) async throws {
        do { try await cdc.send(debugCommand: command) }
        catch { throw MicFirmwareTransportError.disconnected(error.localizedDescription) }
    }

    private func nextResult(deadline: ContinuousClock.Instant) async throws -> USBMaintenanceResult {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw MicFirmwareTransportError.timeout }
        return try await withThrowingTaskGroup(of: USBMaintenanceResult.self) { group in
            group.addTask { try await self.resultMailbox.next() }
            group.addTask {
                try await Task.sleep(for: remaining)
                throw MicFirmwareTransportError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private func nextLine(deadline: ContinuousClock.Instant) async throws -> String {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw MicFirmwareTransportError.timeout }
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await self.lineMailbox.next() }
            group.addTask {
                try await Task.sleep(for: remaining)
                throw MicFirmwareTransportError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private static func nextSequence(after current: UInt16) -> UInt16 {
        let next = current &+ 1
        return next == 0 ? 1 : next
    }
}

actor MicFirmwareLineMailbox {
    private var buffer: [String] = []
    private var waiter: (UUID, CheckedContinuation<String, Error>)?
    private var failure: MicFirmwareTransportError?

    func beginRequest() throws {
        if let failure { throw failure }
        precondition(waiter == nil)
        buffer.removeAll(keepingCapacity: true)
    }

    func yield(_ line: String) {
        guard failure == nil else { return }
        if let current = waiter { waiter = nil; current.1.resume(returning: line) }
        else if buffer.count < 256 { buffer.append(line) }
        else { finish(.unexpectedResponse("maintenance mailbox overflow")) }
    }

    func finish(_ error: MicFirmwareTransportError) {
        guard failure == nil else { return }
        failure = error
        if let current = waiter { waiter = nil; current.1.resume(throwing: error) }
    }

    func next() async throws -> String {
        try Task.checkCancellation()
        if let failure { throw failure }
        if !buffer.isEmpty { return buffer.removeFirst() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                precondition(waiter == nil)
                waiter = (id, continuation)
            }
        } onCancel: { Task { await self.cancel(id) } }
    }

    private func cancel(_ id: UUID) {
        guard let current = waiter, current.0 == id else { return }
        waiter = nil
        current.1.resume(throwing: CancellationError())
    }
}
