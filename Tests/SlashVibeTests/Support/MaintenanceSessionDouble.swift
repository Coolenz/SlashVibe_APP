import Foundation
import SlashVibeDeviceProtocols
import Testing

/// Maintenance session double: records the maintenance requests and debug commands sent by the host app, replying with results, text lines or disconnects per script.
/// Depends only on the protocol layer, shared by host-side driver tests and hosted-assembly tests.
final class MaintenanceSessionDouble: FirmwareMaintenanceSession, FirmwareMaintenanceSessionStarter,
    @unchecked Sendable {
    /// Called when a request is received. The second argument is which request of the same operation this is (starting from 1); returning an empty array means the device does not reply.
    typealias Responder = @Sendable (USBMaintenanceRequest, Int) async throws -> [FirmwareMaintenanceSessionEvent]
    /// Called when a debug command is received, returning the text lines the device replies with.
    typealias DebugResponder = @Sendable (String) -> [FirmwareMaintenanceSessionEvent]

    private let stream: AsyncStream<FirmwareMaintenanceSessionEvent>
    private let continuation: AsyncStream<FirmwareMaintenanceSessionEvent>.Continuation
    private let lock = NSLock()
    private var storedRequests: [USBMaintenanceRequest] = []
    private var storedDebugCommands: [String] = []
    private var operationCounts: [USBMaintenanceOperation: Int] = [:]
    private var storedAcquireCount = 0
    private var storedReleaseCount = 0
    private var storedSendError: (any Error)?

    var events: AsyncStream<FirmwareMaintenanceSessionEvent> { stream }
    var responder: Responder = { _, _ in [] }
    var debugResponder: DebugResponder = { _ in [] }

    init() {
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    var requests: [USBMaintenanceRequest] { lock.withLock { storedRequests } }
    var operations: [USBMaintenanceOperation] { requests.map(\.operation) }
    var debugCommands: [String] { lock.withLock { storedDebugCommands } }
    var acquireCount: Int { lock.withLock { storedAcquireCount } }
    var releaseCount: Int { lock.withLock { storedReleaseCount } }

    /// Number of requests received so far for the same operation.
    func requestCount(of operation: USBMaintenanceOperation) -> Int {
        lock.withLock { operationCounts[operation] ?? 0 }
    }

    /// Subsequent requests and debug commands all throw this error, simulating a serial write failure.
    func failSends(with error: any Error) {
        lock.withLock { storedSendError = error }
    }

    func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession {
        lock.withLock { storedAcquireCount += 1 }
        return self
    }

    func send(_ request: USBMaintenanceRequest) async throws {
        let occurrence = try lock.withLock { () throws -> Int in
            if let storedSendError { throw storedSendError }
            storedRequests.append(request)
            let count = operationCounts[request.operation, default: 0] + 1
            operationCounts[request.operation] = count
            return count
        }
        for event in try await responder(request, occurrence) { emit(event) }
    }

    func send(debugCommand: String) async throws {
        let replies = try lock.withLock { () throws -> [FirmwareMaintenanceSessionEvent] in
            if let storedSendError { throw storedSendError }
            storedDebugCommands.append(debugCommand)
            return debugResponder(debugCommand)
        }
        for event in replies { emit(event) }
    }

    func emit(_ event: FirmwareMaintenanceSessionEvent) {
        continuation.yield(event)
    }

    func release() async {
        lock.withLock { storedReleaseCount += 1 }
        continuation.finish()
    }
}

extension USBMaintenanceResult {
    static func acknowledgement(
        for request: USBMaintenanceRequest,
        argument: UInt32,
        acceptedLength: UInt16? = nil
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(
            operation: request.operation, sequence: request.sequence,
            detail: .acknowledgement(argument: argument, acceptedLength: acceptedLength ?? UInt16(request.payload.count)))
    }

    static func rejection(
        for request: USBMaintenanceRequest,
        code: UInt32 = USBMaintenanceESPError.fail,
        _ reason: String
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(operation: request.operation, sequence: request.sequence,
                             detail: .rejected(code: code, reason: reason))
    }

    static func capabilities(
        for request: USBMaintenanceRequest,
        flags: UInt16,
        blockLength: UInt16 = 512,
        resources: USBMaintenanceResourceLayout? = nil
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(operation: request.operation, sequence: request.sequence,
                             detail: .capabilities(.init(maximumBlockLength: blockLength, flags: flags, resources: resources)))
    }

    static func screenStatus(
        for request: USBMaintenanceRequest,
        active: Bool = true,
        finished: Bool = false,
        written: UInt32,
        expected: UInt32,
        partition: String = "ota_1"
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(operation: request.operation, sequence: request.sequence, detail: .screenStatus(
            .init(active: active, finished: finished, written: written, expected: expected, partition: partition)))
    }

    static func screenDone(
        for request: USBMaintenanceRequest,
        written: UInt32,
        partition: String = "ota_1"
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(operation: request.operation, sequence: request.sequence,
                             detail: .screenDone(written: written, partition: partition))
    }

    static func bridge(
        for request: USBMaintenanceRequest,
        state: UInt8,
        detail: UInt8 = 0,
        nextOffset: UInt32,
        maximumChunkLength: UInt16 = 192,
        revision: UInt32 = 0x0100_0001
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(operation: request.operation, sequence: request.sequence, detail: .bridge(
            .init(state: state, detail: detail, nextOffset: nextOffset,
                  maximumChunkLength: maximumChunkLength, revision: revision)))
    }

    static func resources(
        for request: USBMaintenanceRequest,
        state: UInt8 = USBResourceTransactionStatus.idleState,
        runningSlot: UInt8 = 0,
        configuredSlot: UInt8 = 0,
        targetSlot: UInt8 = 1,
        accepted: UInt32 = 0,
        durable: UInt32 = 0,
        expected: UInt32 = 0,
        bundleID: Data? = nil
    ) -> USBMaintenanceResult {
        USBMaintenanceResult(operation: request.operation, sequence: request.sequence, detail: .resources(
            .init(state: state, runningSlot: runningSlot, configuredSlot: configuredSlot, targetSlot: targetSlot,
                  accepted: accepted, durable: durable, expected: expected, bundleID: bundleID)))
    }
}

/// Maintenance capability bits of a normal application (HELLO branch of `usb_ota_binary_adapter.c`): Screen OTA, TX, RX, plus two reserved bits.
let screenApplicationCapabilities: UInt16 = 0x01 | 0x02 | 0x20 | 0x40

/// Device-side UI resource layout consistent with `ScreenUIResourceBundleCodec`.
let matchingResourceLayout = USBMaintenanceResourceLayout(
    schema: 1,
    assetSlotByteCount: UInt32(ScreenUIResourceBundleCodec.assetsMaximum),
    appSlotByteCount: UInt32(ScreenUIResourceBundleCodec.appMaximum),
    layoutSHA256: ScreenUIResourceBundleCodec.layout,
    profile: "real_v6_boe_3_97_no_small")

/// Scripted device that answers P4 application upgrade per firmware semantics (`usb_ota_binary_adapter.c`).
final class ScreenOTADeviceScript: @unchecked Sendable {
    enum FailureKind: Sendable, Equatable {
        /// Accepts the request but does not reply. `applied` indicates whether the data block has already been written into the image.
        case silent(applied: Bool)
        case disconnect
        case reject
        case wrongAcknowledgement
    }

    struct Fault: Sendable, Equatable {
        var operation: USBMaintenanceOperation
        /// Injected on the Nth hit of this operation; nil means every time.
        var occurrence: Int? = nil
        var kind: FailureKind
    }

    struct Options: Sendable {
        var capabilitiesFlags: UInt16 = screenApplicationCapabilities
        var blockLength: UInt16 = 512
        var resources: USBMaintenanceResourceLayout? = nil
        var faults: [Fault] = []
        /// Number of written bytes reported by STATUS; nil means the number of bytes actually received.
        var statusWritten: UInt32? = nil
        var doneBeforeEndAcknowledgement = false
        var suppressEndResponses = false
    }

    let options: Options
    private let lock = NSLock()
    private var counts: [USBMaintenanceOperation: Int] = [:]
    private var image = Data()
    private var imageByteCount: UInt32 = 0

    init(_ options: Options = Options()) {
        self.options = options
    }

    var receivedImage: Data { lock.withLock { image } }

    func respond(to request: USBMaintenanceRequest) -> [FirmwareMaintenanceSessionEvent] {
        let count = lock.withLock { () -> Int in
            let count = counts[request.operation, default: 0] + 1
            counts[request.operation] = count
            return count
        }
        if let fault = options.faults.first(where: {
            $0.operation == request.operation && ($0.occurrence == nil || $0.occurrence == count)
        }) {
            switch fault.kind {
            case .silent(let applied):
                if applied, request.operation == .screenData { apply(request) }
                return []
            case .disconnect:
                return [.disconnected(reason: "USB removed")]
            case .reject:
                return [.result(.rejection(for: request, "flash failed"))]
            case .wrongAcknowledgement:
                return [.result(.acknowledgement(for: request, argument: request.argument,
                                                 acceptedLength: UInt16(request.payload.count + 1)))]
            }
        }
        switch request.operation {
        case .capabilities:
            return [.result(.capabilities(for: request, flags: options.capabilitiesFlags,
                                           blockLength: options.blockLength, resources: options.resources))]
        case .screenAbort:
            return [.result(.acknowledgement(for: request, argument: 0, acceptedLength: 0))]
        case .screenBegin:
            lock.withLock {
                imageByteCount = request.argument
                image = Data()
            }
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        case .screenData:
            apply(request)
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        case .screenStatus:
            let written = lock.withLock { options.statusWritten ?? UInt32(image.count) }
            return [.result(.screenStatus(for: request, written: written, expected: imageByteCount))]
        case .screenEnd:
            guard !options.suppressEndResponses else { return [] }
            let acknowledgement = FirmwareMaintenanceSessionEvent.result(
                .acknowledgement(for: request, argument: imageByteCount, acceptedLength: 0))
            let done = FirmwareMaintenanceSessionEvent.result(.screenDone(for: request, written: imageByteCount))
            return options.doneBeforeEndAcknowledgement ? [done, acknowledgement] : [acknowledgement, done]
        default:
            Issue.record("App-only transfer unexpectedly sent \(request.operation)")
            return []
        }
    }

    private func apply(_ request: USBMaintenanceRequest) {
        lock.withLock {
            let offset = Int(request.argument)
            let end = offset + request.payload.count
            if image.count < end { image.append(Data(repeating: 0, count: end - image.count)) }
            image.replaceSubrange(offset..<end, with: request.payload)
        }
    }
}
