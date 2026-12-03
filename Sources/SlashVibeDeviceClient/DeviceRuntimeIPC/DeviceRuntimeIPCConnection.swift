import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// On-wire form of the firmwareSessionEvents stream; correlated by sessionId to the session obtained from acquireSession.
struct DeviceRuntimeIPCFirmwareSessionEventCarrier: Decodable, Sendable {
    let sessionId: String
    let event: FirmwareMaintenanceSessionEvent
}

enum DeviceRuntimeIPCConnectionError: Error, Equatable {
    case connectFailed(Int32)
    case timeout
    case connClosed
    case capacityExceeded
    case ipc(code: String, domainTag: String?, detail: String?)

    init(_ error: DeviceRuntimeIPCError) {
        switch error.code {
        case .timeout: self = .timeout
        case .connClosed: self = .connClosed
        case .capacityExceeded: self = .capacityExceeded
        case .unsupportedVersion, .unknownOp, .invalidPayload, .notReady:
            self = .ipc(code: error.code.rawValue, domainTag: error.domainTag, detail: error.detail)
        case .domainError:
            self = .ipc(code: error.code.rawValue, domainTag: error.domainTag, detail: error.detail)
        }
    }
}

/// Latest-value box of the capability snapshot: the port's capability property is a synchronous read, reading the
/// latest-wins snapshot maintained jointly by the handshake and the capabilities stream.
final class DeviceRuntimeIPCCapabilityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: DeviceRuntimeIPCCapabilities?

    func load() -> DeviceRuntimeIPCCapabilities? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func store(_ value: DeviceRuntimeIPCCapabilities) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func clear() {
        lock.lock()
        value = nil
        lock.unlock()
    }
}

/// Single-subscription-surface fan-out: each port takes its own stream, so multiple subscribers of the same underlying data do not starve one another.
/// The backpressure policy is expressed by the subscriber-side bufferingPolicy (latest-wins streams use bufferingNewest(1)).
/// The hub lifecycle spans helper restarts: when host supervision restarts the helper with backoff the streams do not break,
/// and only an explicit shutdown terminates them (device-runtime-ipc-v1.md "Connection and handshake").
/// A latest-wins hub (retainsLatest) replays the latest value on subscribe: a late-joining subscriber
/// also sees the current connection state / capability snapshot, consistent with the in-process broadcaster replaying on subscribe.
final class DeviceRuntimeIPCStreamFanout<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
    private var finished = false
    private let retainsLatest: Bool
    private var latest: Element?

    init(retainsLatest: Bool = false) {
        self.retainsLatest = retainsLatest
    }

    func subscribe(
        _ policy: AsyncStream<Element>.Continuation.BufferingPolicy
    ) -> AsyncStream<Element> {
        let id = UUID()
        let hub = self
        return AsyncStream(bufferingPolicy: policy) { continuation in
            hub.lock.lock()
            if hub.finished {
                continuation.finish()
            } else {
                hub.continuations[id] = continuation
                if let latest = hub.latest {
                    continuation.yield(latest)
                }
            }
            hub.lock.unlock()
            continuation.onTermination = { _ in
                hub.lock.lock()
                hub.continuations.removeValue(forKey: id)
                hub.lock.unlock()
            }
        }
    }

    func yield(_ element: Element) {
        lock.lock()
        if retainsLatest {
            latest = element
        }
        let targets = Array(continuations.values)
        lock.unlock()
        for continuation in targets {
            continuation.yield(element)
        }
    }

    func finish() {
        lock.lock()
        finished = true
        let targets = Array(continuations.values)
        continuations.removeAll()
        lock.unlock()
        for continuation in targets {
            continuation.finish()
        }
    }
}

/// Concurrent-write probe on the same connection. The host send side has several independent write paths (requests and receipts each take one),
/// and after being serialized via `writeQueue` only one write should ever be in flight on the same fd. Here we only record "how many
/// writes are on the same fd right now" without changing behavior: a concurrency >1 means serialization failed, and the peer's subsequent frame decode failure
/// means the byte stream was corrupted; only write timeouts mean the peer's read side stalled.
final class DeviceRuntimeIPCWriteProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var inFlight = 0
    private var maximum = 0

    /// Returns the number of concurrent writes after entering (including itself).
    func begin() -> Int {
        lock.lock()
        defer { lock.unlock() }
        inFlight += 1
        maximum = max(maximum, inFlight)
        return inFlight
    }

    func end() {
        lock.lock()
        inFlight = max(0, inFlight - 1)
        lock.unlock()
    }

    /// Peak concurrent writes observed in this session; logged along with the disconnect reason when the session ends.
    var maximumInFlight: Int {
        lock.lock()
        defer { lock.unlock() }
        return maximum
    }
}

/// Host-side IPC connection: blocking connect, hello/helloAck handshake, request-response correlated by id,
/// events channel fanned out per stream, reverse requests (cli.*) dispatched to the host handler.
/// Session disconnect: in-flight requests fail with connClosed, the capability snapshot is cleared, connectionStates re-emits
/// disconnected, and the streams stay alive waiting for reconnect (attach a new socket path + re-handshake);
/// only an explicit shutdown terminates all streams.
actor DeviceRuntimeIPCConnection {
    static let helloOp = "hello"

    /// Session event outlet: the assembly root connects `SlashVibeLog` (devicePlugin category, the same
    /// logger category as the helper side), so both ends of a disconnect land in the same filter. Silent when not injected.
    /// Evidence lines take notice and above: notice is the os_log default level and is persisted; info goes only to the in-memory ring
    /// buffer and cannot be found afterwards with `log show`.
    private let log: @Sendable (String, LogLevel) -> Void
    /// Slow-write threshold: a normal write takes sub-millisecond; exceeding this means the peer's read side or the kernel buffer is applying pressure.
    private static let slowWriteMilliseconds: UInt64 = 100

    let connectionStates = DeviceRuntimeIPCStreamFanout<ScreenConnectionState>(retainsLatest: true)
    let capabilities = DeviceRuntimeIPCStreamFanout<DeviceRuntimeIPCCapabilities>(retainsLatest: true)
    let inboundEvents = DeviceRuntimeIPCStreamFanout<ScreenInboundObservation>()
    let settingsResponses = DeviceRuntimeIPCStreamFanout<ScreenSettingsResponse>()
    let firmwareSessionEvents = DeviceRuntimeIPCStreamFanout<DeviceRuntimeIPCFirmwareSessionEventCarrier>()
    let projectionResults = DeviceRuntimeIPCStreamFanout<DisplaySnapshotResult>()
    let inputDiagnostics = DeviceRuntimeIPCStreamFanout<ScreenDebugInputDiagnosticsObservation>()
    let pluginInputEvents = DeviceRuntimeIPCStreamFanout<DevicePluginDisplayInputEvent>()
    let displayChannelStates = DeviceRuntimeIPCStreamFanout<DisplayChannel>(retainsLatest: true)
    let capabilityBox = DeviceRuntimeIPCCapabilityBox()

    typealias ReverseHandler = @Sendable (Data?) async throws -> Data?
    private var reverseHandlers: [String: ReverseHandler] = [:]

    private var fd: Int32 = -1
    private var pending: [UUID: CheckedContinuation<DeviceRuntimeIPCResponse, Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private var sessionActive = false
    private var terminated = false
    /// The how-many-th attach within this process (incremented on each helper restart); session logs use it to distinguish before and after a restart.
    private var sessionIndex = 0
    private let writeProbe = DeviceRuntimeIPCWriteProbe()
    /// Only one frame is allowed to be written at a time on the same fd; requests and receipts share this serial queue: when two writes run concurrently,
    /// the bytes of one write land in the middle of another frame's payload, and the peer decodes a garbage length from the frame header and disconnects.
    /// The single-writer semantics of the write side match the helper's `DeviceRuntimeIPCSender`.
    private let writeQueue = DispatchQueue(
        label: "com.slashvibe.desktop.deviceRuntime.ipcWrite", qos: .userInitiated)

    init(log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }) {
        self.log = log
    }

    /// Establish a session (shared by first connect and reconnect): start the read loop immediately after connect.
    func attach(socketPath: String) throws {
        guard !sessionActive, !terminated else {
            throw DeviceRuntimeIPCConnectionError.connClosed
        }
        let descriptor = try Self.connectFD(socketPath: socketPath)
        fd = descriptor
        sessionActive = true
        sessionIndex += 1
        let connection = self
        readerTask = Task.detached(priority: .userInitiated) {
            await connection.readLoop(fd: descriptor) ?? ()
        }
    }

    func shutdown() async {
        guard !terminated else { return }
        terminated = true
        // Mark inactive first, then close the fd: if the read loop is woken by the fd closing, it must not go through failSession and leave a
        // disconnect log shaped like a crash.
        let wasActive = sessionActive
        sessionActive = false
        failPendingAndClose()
        if wasActive {
            log("ipc.session end side=host session=#\(sessionIndex) cause=shutdown", .info)
        }
        connectionStates.finish()
        capabilities.finish()
        inboundEvents.finish()
        settingsResponses.finish()
        firmwareSessionEvents.finish()
        projectionResults.finish()
        inputDiagnostics.finish()
        pluginInputEvents.finish()
        displayChannelStates.finish()
    }

    // MARK: - Requests

    /// Send an op request and wait for the response. Register pending before writing the frame, so a response arriving before registration is not lost;
    /// when a timeout arrives before the response, revoke pending, and a late response is dropped as an orphan.
    func request(_ op: String, args: Data?, timeout: TimeInterval) async throws -> Data? {
        guard sessionActive, !terminated else { throw DeviceRuntimeIPCConnectionError.connClosed }
        let id = UUID()
        let request = DeviceRuntimeIPCRequest(id: id, op: op, args: args)
        let payload = (try? JSONEncoder().encode(request)) ?? Data()
        return try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask { [weak self] in
                try await self?.awaitResponse(id: id, frame: DeviceRuntimeIPCFrame(
                    channel: .control, kind: .message, payload: payload).encoded)
            }
            group.addTask { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(timeout))
                } catch {
                    // A cancellation caused by the response arriving first does not constitute a timeout.
                    return nil
                }
                await self?.cancelPending(id: id)
                throw DeviceRuntimeIPCConnectionError.timeout
            }
            let result = try await group.next()
            group.cancelAll()
            return result ?? nil
        }
    }

    func handshake(client: String, timeout: TimeInterval) async throws -> DeviceRuntimeIPCCapabilities {
        let hello = DeviceRuntimeIPCHello(client: client)
        let args = (try? JSONEncoder().encode(hello)) ?? Data()
        do {
            let result = try await request(Self.helloOp, args: args, timeout: timeout)
            guard let result,
                  let ack = try? JSONDecoder().decode(DeviceRuntimeIPCHelloAck.self, from: result) else {
                throw DeviceRuntimeIPCConnectionError.connClosed
            }
            capabilityBox.store(ack.capabilities)
            log("ipc.session start side=host session=#\(sessionIndex)", .notice)
            return ack.capabilities
        } catch {
            log(
                "ipc.handshake failed side=host session=#\(sessionIndex) reason=\(error)",
                .error)
            throw error
        }
    }

    // MARK: - Reverse requests (helper → host, CLI control surface forwarding)

    func setReverseHandler(op: String, handler: @escaping ReverseHandler) {
        reverseHandlers[op] = handler
    }

    private func dispatchReverse(_ request: DeviceRuntimeIPCRequest) async {
        guard let handler = reverseHandlers[request.op] else {
            writeControlFrame(DeviceRuntimeIPCResponse.failure(
                id: request.id,
                error: DeviceRuntimeIPCError(code: .unknownOp, detail: request.op)))
            return
        }
        let response: DeviceRuntimeIPCResponse
        do {
            let result = try await handler(request.args)
            response = .success(id: request.id, result: result)
        } catch let error as DeviceRuntimeIPCError {
            response = .failure(id: request.id, error: error)
        } catch {
            response = .failure(
                id: request.id,
                error: DeviceRuntimeIPCError(code: .notReady, detail: String(describing: error)))
        }
        writeControlFrame(response)
    }

    private func writeControlFrame(_ response: DeviceRuntimeIPCResponse) {
        guard sessionActive, !terminated else { return }
        let payload = (try? JSONEncoder().encode(response)) ?? Data()
        let frame = DeviceRuntimeIPCFrame(channel: .control, kind: .message, payload: payload).encoded
        let fd = self.fd
        let probe = writeProbe
        let queue = writeQueue
        let log = self.log
        queue.async { [weak self] in
            if !Self.writeFrame(frame, fd: fd, probe: probe, label: "controlResponse", log: log) {
                Task {
                    await self?.failSession(
                        cause: "writeFailed label=controlResponse", level: .error)
                }
            }
        }
    }

    // MARK: - Read loop and routing

    private func awaitResponse(id: UUID, frame: Data) async throws -> Data? {
        let response: DeviceRuntimeIPCResponse = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            let fd = self.fd
            let probe = writeProbe
            let queue = writeQueue
            let log = self.log
            queue.async {
                if !Self.writeFrame(frame, fd: fd, probe: probe, label: "request", log: log) {
                    Task { await self.failPending(id: id) }
                }
            }
        }
        guard response.ok else {
            throw DeviceRuntimeIPCConnectionError(response.error ?? DeviceRuntimeIPCError(code: .connClosed))
        }
        return response.result
    }

    private func cancelPending(id: UUID) {
        if let continuation = pending.removeValue(forKey: id) {
            continuation.resume(throwing: DeviceRuntimeIPCConnectionError.timeout)
        }
    }

    private func failPending(id: UUID) {
        if let continuation = pending.removeValue(forKey: id) {
            continuation.resume(throwing: DeviceRuntimeIPCConnectionError.connClosed)
        }
    }

    /// A blocking read must run on the global executor (nonisolated): if the actor executor is occupied by read,
    /// request registration (awaitResponse) and disconnect teardown would all queue up and deadlock. Hop back to the actor per frame for routing.
    private nonisolated func readLoop(fd: Int32) async {
        var decoder = DeviceRuntimeIPCFrameDecoder()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let received = read(fd, &buffer, buffer.count)
            if received > 0 {
                let frames: [DeviceRuntimeIPCFrame]
                do {
                    frames = try decoder.append(Data(buffer[0..<received]))
                } catch {
                    await failSession(
                        cause: "frameDecode raw=\(String(describing: error)) chunk_bytes=\(received)",
                        level: .error)
                    return
                }
                for frame in frames {
                    let alive = await route(frame)
                    if !alive { return }
                }
                continue
            }
            if received == 0 {
                await failSession(cause: "peerClosed", level: .notice)
                return
            }
            let readError = errno
            if readError != EINTR {
                await failSession(cause: "readFailed errno=\(readError)", level: .notice)
                return
            }
        }
    }

    /// Returning false means the session has ended and the read loop exits.
    private func route(_ frame: DeviceRuntimeIPCFrame) -> Bool {
        switch frame.channel {
        case .control:
            guard frame.kind == .message else { return true }
            // The envelope is isomorphic in both directions (device-runtime-ipc-v1.md "control channel"): a request carries `op` and a response carries `ok`,
            // the two have mutually exclusive fields, so decode order creates no ambiguity.
            if let request = try? JSONDecoder().decode(DeviceRuntimeIPCRequest.self, from: frame.payload) {
                Task { await dispatchReverse(request) }
                return true
            }
            if let response = try? JSONDecoder().decode(DeviceRuntimeIPCResponse.self, from: frame.payload) {
                // Orphan responses (arriving late after a timeout race) are legitimately dropped.
                if let continuation = pending.removeValue(forKey: response.id) {
                    continuation.resume(returning: response)
                }
                return true
            }
            failSession(
                cause: "controlFrameUndecodable bytes=\(frame.payload.count)", level: .error)
            return false
        case .events:
            guard frame.kind == .message,
                  let envelope = try? JSONDecoder().decode(DeviceRuntimeIPCEventEnvelope.self, from: frame.payload) else { return true }
            if let dropped = envelope.dropped, dropped > 0 {
                log(
                    "ipc.events dropped side=host session=#\(sessionIndex) stream=\(envelope.stream) count=\(dropped)",
                    .notice)
            }
            if let payload = envelope.payload {
                routeEventEnvelope(envelope.stream, payload: payload)
            }
            return true
        }
    }

    private func routeEventEnvelope(_ stream: String, payload: Data) {
        switch DeviceRuntimeIPCStream(rawValue: stream) {
        case .connectionStates:
            if let value = try? JSONDecoder().decode(ScreenConnectionState.self, from: payload) {
                connectionStates.yield(value)
            }
        case .capabilities:
            if let snapshot = try? JSONDecoder().decode(DeviceRuntimeIPCCapabilities.self, from: payload) {
                capabilityBox.store(snapshot)
                capabilities.yield(snapshot)
            }
        case .inboundEvents:
            if let value = try? JSONDecoder().decode(ScreenInboundObservation.self, from: payload) {
                inboundEvents.yield(value)
            }
        case .settingsResponses:
            if let value = try? JSONDecoder().decode(ScreenSettingsResponse.self, from: payload) {
                settingsResponses.yield(value)
            }
        case .firmwareSessionEvents:
            if let value = try? JSONDecoder().decode(DeviceRuntimeIPCFirmwareSessionEventCarrier.self, from: payload) {
                firmwareSessionEvents.yield(value)
            }
        case .projectionResults:
            if let value = try? JSONDecoder().decode(DisplaySnapshotResult.self, from: payload) {
                projectionResults.yield(value)
            }
        case .inputDiagnostics:
            if let value = try? JSONDecoder().decode(ScreenDebugInputDiagnosticsObservation.self, from: payload) {
                inputDiagnostics.yield(value)
            }
        case .pluginInputEvents:
            if let value = try? JSONDecoder().decode(DevicePluginDisplayInputEvent.self, from: payload) {
                pluginInputEvents.yield(value)
            }
        case .displayChannelStates:
            if let value = try? JSONDecoder().decode(DisplayChannel.self, from: payload) {
                displayChannelStates.yield(value)
            }
        case nil:
            // Unknown stream names are ignored for forward compatibility: a new stream does not break an old client.
            break
        }
    }

    /// Teardown on session disconnect (read EOF / decode failure / peer closed / write failure): the streams stay alive waiting for reconnect;
    /// re-emit disconnected so consumers take the existing disconnect path. cause and level go only into the log and play no part in judgment:
    /// protocol violations and write failures are error, and a peer disconnect is notice.
    private func failSession(cause: String, level: LogLevel) {
        guard sessionActive || !pending.isEmpty else { return }
        let writeInflightMaximum = writeProbe.maximumInFlight
        log(
            "ipc.session end side=host session=#\(sessionIndex) cause=\(cause) write_inflight_max=\(writeInflightMaximum)",
            level)
        sessionActive = false
        readerTask?.cancel()
        readerTask = nil
        failPendingAndClose()
        capabilityBox.clear()
        if !terminated {
            connectionStates.yield(.disconnected)
        }
    }

    private func failPendingAndClose() {
        for continuation in pending.values {
            continuation.resume(throwing: DeviceRuntimeIPCConnectionError.connClosed)
        }
        pending.removeAll()
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    private nonisolated static func connectFD(socketPath: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw DeviceRuntimeIPCConnectionError.connectFailed(errno) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard !pathBytes.isEmpty,
              pathBytes.count <= MemoryLayout<sockaddr_un>.size - MemoryLayout<sa_family_t>.size - 1 else {
            Darwin.close(fd)
            throw DeviceRuntimeIPCConnectionError.connectFailed(ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(fd)
            throw DeviceRuntimeIPCConnectionError.connectFailed(code)
        }
        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        var sendTimeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    /// A single write: record concurrency and elapsed time, then hand to `writeAll`. Serialization is in `writeQueue`; here only
    /// "a second write in flight on the same fd" and "this write's elapsed time" are carried into the unified log.
    private nonisolated static func writeFrame(
        _ data: Data,
        fd: Int32,
        probe: DeviceRuntimeIPCWriteProbe,
        label: String,
        log: @Sendable (String, LogLevel) -> Void
    ) -> Bool {
        let inflight = probe.begin()
        defer { probe.end() }
        if inflight > 1 {
            // Warning level: two writes sharing one fd corrupt the byte stream, and this should not appear when serialization is in place.
            log(
                "ipc.write overlap side=host inflight=\(inflight) label=\(label) bytes=\(data.count)",
                .warning)
        }
        let started = DispatchTime.now().uptimeNanoseconds
        let failure = writeAll(fd, data)
        let elapsedMilliseconds = (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        if let failure {
            log(
                "ipc.write failed side=host label=\(label) bytes=\(data.count) errno=\(failure) elapsed_ms=\(elapsedMilliseconds)",
                .error)
            return false
        }
        if elapsedMilliseconds >= Self.slowWriteMilliseconds {
            log(
                "ipc.write slow side=host label=\(label) bytes=\(data.count) elapsed_ms=\(elapsedMilliseconds)",
                .notice)
        }
        return true
    }

    /// Blocking write of the full buffer; returning nil means the write finished, and non-nil is the errno on failure
    /// (the connection has SO_SNDTIMEO configured, and a timeout lands as EAGAIN).
    private nonisolated static func writeAll(_ fd: Int32, _ data: Data) -> Int32? {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < data.count {
                let written = write(fd, raw.baseAddress!.advanced(by: offset), data.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                if written < 0 && errno == EINTR {
                    continue
                }
                return errno
            }
            return nil
        }
    }
}
