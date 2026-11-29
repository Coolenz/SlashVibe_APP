import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Device runtime IPC server. When the host launches the helper it injects a random socket path (directory 0600),
/// and this server serves a single connection on that path: after the hello/helloAck handshake it dispatches ops to the six ports,
/// and the four port streams are forwarded under the contract policy. Closing the connection ends the session — no connection-level reconnect,
/// and the host restarts the whole helper with backoff (ADR 0009).
public actor DeviceRuntimeIPCServer {
    /// The handshake op is not in the op catalog: hello reuses the control channel request/response envelope,
    /// carries `DeviceRuntimeIPCHello` with `op: "hello"`, and the ack is the `DeviceRuntimeIPCHelloAck` in result.
    private static let helloOp = "hello"

    public struct Ports: Sendable {
        public let runtime: any ScreenRuntimeTransport
        public let projection: any DisplayProjectionTransport
        public let settings: any ScreenSettingsTransport
        public let debug: any ScreenDebugTransport
        public let maintenance: any FirmwareMaintenanceSessionStarter
            & ScreenFirmwareDeviceInspector
            & ScreenFirmwareDeviceRestartPort
            & DeviceLightMaintenanceSource
        public let pluginDisplay: any PluginDisplaySessionLifecycle
        /// Direct runtime call surface outside the port family (the sending end of HostStateRelay and RecordingStateRelay);
        /// the helper side is provided by the transport, and the test side injects a stand-in.
        public let sendHostDisplayState: @Sendable (HostDisplayPowerState, EndpointBindingGeneration) async throws -> Void
        public let sendRecordingState: @Sendable (USBRecordingState, EndpointBindingGeneration) async throws -> Void
        /// Same as above: LED control, tutorial polling.
        public let requestBoardLED: @Sendable (Bool?) async throws -> ScreenLEDObservation
        public let requestInputDiagnostics: @Sendable () async throws -> Void
        public let inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation>
        public let pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent>
        public let displayChannelStates: AsyncStream<DisplayChannel>

        public init(
            runtime: any ScreenRuntimeTransport,
            projection: any DisplayProjectionTransport,
            settings: any ScreenSettingsTransport,
            debug: any ScreenDebugTransport,
            maintenance: any FirmwareMaintenanceSessionStarter
                & ScreenFirmwareDeviceInspector
                & ScreenFirmwareDeviceRestartPort
                & DeviceLightMaintenanceSource,
            pluginDisplay: any PluginDisplaySessionLifecycle,
            sendHostDisplayState: @escaping @Sendable (HostDisplayPowerState, EndpointBindingGeneration) async throws -> Void,
            sendRecordingState: @escaping @Sendable (USBRecordingState, EndpointBindingGeneration) async throws -> Void,
            requestBoardLED: @escaping @Sendable (Bool?) async throws -> ScreenLEDObservation,
            requestInputDiagnostics: @escaping @Sendable () async throws -> Void,
            inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation>,
            pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent>,
            displayChannelStates: AsyncStream<DisplayChannel> = AsyncStream { $0.finish() }
        ) {
            self.runtime = runtime
            self.projection = projection
            self.settings = settings
            self.debug = debug
            self.maintenance = maintenance
            self.pluginDisplay = pluginDisplay
            self.sendHostDisplayState = sendHostDisplayState
            self.sendRecordingState = sendRecordingState
            self.requestBoardLED = requestBoardLED
            self.requestInputDiagnostics = requestInputDiagnostics
            self.inputDiagnostics = inputDiagnostics
            self.pluginInputEvents = pluginInputEvents
            self.displayChannelStates = displayChannelStates
        }
    }

    public struct Configuration: Sendable {
        public var socketPath: String
        public var maximumPendingRequests: Int = 64
        public var senderLimits: DeviceRuntimeIPCSender.Limits = .default
        /// Log outlet for session events: the helper main connects the device runtime's existing logger; silent when not injected.
        public var log: @Sendable (String, LogLevel) -> Void = { _, _ in }
        /// Callback after the session ends (connection closed, write failed, or stop); the helper main exits on it.
        public var onSessionEnd: (@Sendable () async -> Void)?

        public init(socketPath: String) {
            self.socketPath = socketPath
        }
    }

    private enum Phase {
        case idle
        case listening(listenFD: Int32, acceptTask: Task<Void, Never>)
        case session(fd: Int32, readerTask: Task<Void, Never>)
        case stopped
    }

    private let ports: Ports
    private let configuration: Configuration
    private var phase: Phase = .idle
    private var sender: DeviceRuntimeIPCSender?
    private var handshakeDone = false
    private var pendingRequests = 0
    private var pumpTasks: [Task<Void, Never>] = []
    private var otaSessions: [String: (session: any FirmwareMaintenanceSession, pump: Task<Void, Never>)] = [:]
    private var lastCapabilities: DeviceRuntimeIPCCapabilities?
    /// In-flight waits of helper → host reverse requests (cli.*); ids are minted independently of the host-side requests.
    private var reversePending: [UUID: CheckedContinuation<DeviceRuntimeIPCResponse, Error>] = [:]

    public init(ports: Ports, configuration: Configuration) {
        self.ports = ports
        self.configuration = configuration
    }

    public func start() throws {
        guard case .idle = phase else { return }
        let listenFD = try makeListeningSocket(at: configuration.socketPath)
        let acceptTask = Task.detached(priority: .background) { [weak self, listenFD] in
            let accepted = accept(listenFD, nil, nil)
            // errno is thread-private: reading it after hopping across actors is unreliable, so it must be taken at the point where accept returns.
            let acceptErrno = accepted < 0 ? errno : 0
            await self?.acceptConnection(accepted, listener: listenFD, acceptErrno: acceptErrno)
        }
        phase = .listening(listenFD: listenFD, acceptTask: acceptTask)
    }

    public func stop() async {
        await teardown(closeListen: true)
    }

    // MARK: - Connection lifecycle

    private func acceptConnection(_ accepted: Int32, listener: Int32, acceptErrno: Int32) async {
        guard case .listening(let listenFD, let acceptTask) = phase, listener == listenFD else {
            if accepted >= 0 { Darwin.close(accepted) }
            return
        }
        acceptTask.cancel()
        guard accepted >= 0 else {
            // Single-session lifecycle: the listening task waits for a connection only once; stop on an accept failure.
            configuration.log("ipc.accept failed side=helper errno=\(acceptErrno)", .error)
            phase = .stopped
            return
        }
        Self.configureAcceptedSocket(accepted)
        let sender = DeviceRuntimeIPCSender(
            fd: accepted,
            limits: configuration.senderLimits,
            log: configuration.log,
            onClosed: { [weak self] in
                await self?.teardown(closeListen: false)
            }
        )
        self.sender = sender
        await sender.start()
        let readerTask = Task.detached(priority: .userInitiated) { [weak self, accepted] in
            await self?.readLoop(fd: accepted) ?? ()
        }
        phase = .session(fd: accepted, readerTask: readerTask)
    }

    /// A blocking read must run on the global executor (nonisolated): if the actor executor is occupied by read,
    /// op dispatch and response sending would all queue up and deadlock. Hop back to the actor per frame to handle.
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
                    // Length prefix and channel/type byte validation failed: the peer's byte stream is corrupted or misaligned,
                    // and frame boundaries can no longer be located on this connection.
                    await endFromReader(
                        "frameDecode raw=\(String(describing: error)) chunk_bytes=\(received)",
                        level: .error)
                    return
                }
                for frame in frames {
                    let alive = await handleFrame(frame)
                    if !alive { return }
                }
                continue
            }
            if received == 0 {
                await endFromReader("peerClosed", level: .notice)
                return
            }
            let readError = errno
            if readError != EINTR {
                await endFromReader("readFailed errno=\(readError)", level: .notice)
                return
            }
        }
    }

    /// Session end on the read-loop side, guaranteeing exactly one end per session. When the session has already been wrapped up by an explicit stop, or
    /// the send side has already closed the fd due to a write failure, the read loop being woken afterwards is only a result; the cause is traced elsewhere, and here only wrap-up is done.
    private func endFromReader(_ cause: String, level: LogLevel) async {
        var sessionLive = false
        if case .session = phase { sessionLive = true }
        let senderClosed = await sender?.isClosed == true
        if sessionLive, !senderClosed {
            configuration.log("ipc.session end side=helper cause=\(cause)", level)
        }
        await teardown(closeListen: false)
    }

    /// Returning false means the connection has ended and the read loop exits.
    /// Control frames are bidirectional: first decode as a response envelope (has an `ok` field) to match an in-flight reverse request,
    /// then as a request envelope (has an `op` field); only when both fail to decode is it a protocol violation.
    private func handleFrame(_ frame: DeviceRuntimeIPCFrame) async -> Bool {
        guard frame.channel == .control else {
            // The host is allowed to send only control; an events-direction frame is a protocol violation.
            configuration.log(
                "ipc.session end side=helper cause=unexpectedChannel channel=\(frame.channel.rawValue)",
                .error)
            await teardown(closeListen: false)
            return false
        }
        if let response = try? JSONDecoder().decode(DeviceRuntimeIPCResponse.self, from: frame.payload) {
            if let continuation = reversePending.removeValue(forKey: response.id) {
                continuation.resume(returning: response)
                return true
            }
            // Late receipt: the host already revoked the wait on timeout, so end the session; traced separately from "byte stream misalignment".
            configuration.log(
                "ipc.session end side=helper cause=orphanResponse bytes=\(frame.payload.count)",
                .error)
            await teardown(closeListen: false)
            return false
        }
        guard let request = try? JSONDecoder().decode(DeviceRuntimeIPCRequest.self, from: frame.payload) else {
            configuration.log(
                "ipc.session end side=helper cause=controlFrameUndecodable bytes=\(frame.payload.count) head=\(Self.hexPrefix(frame.payload))",
                .error)
            await teardown(closeListen: false)
            return false
        }
        if !handshakeDone {
            return await handleHandshake(request)
        }
        await dispatch(request)
        return true
    }

    /// Hexadecimal of the first payload byte: in a misaligned frame the first byte is often the JPEG tail of the previous frame.
    private static func hexPrefix(_ data: Data, limit: Int = 24) -> String {
        data.prefix(limit).map { String(format: "%02x", $0) }.joined()
    }

    private func handleHandshake(_ request: DeviceRuntimeIPCRequest) async -> Bool {
        guard request.op == Self.helloOp else {
            configuration.log("ipc.handshake rejected side=helper reason=hello required", .error)
            await respond(.failure(id: request.id, error: DeviceRuntimeIPCError(code: .notReady, detail: "hello required")))
            await teardown(closeListen: false)
            return false
        }
        guard let hello = try? DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCHello.self, from: request.args),
              hello.protocolVersion == DeviceRuntimeIPCHello.protocolVersion else {
            configuration.log(
                "ipc.handshake rejected side=helper reason=unsupportedVersion", .error)
            await respond(.failure(id: request.id, error: DeviceRuntimeIPCError(code: .unsupportedVersion)))
            await teardown(closeListen: false)
            return false
        }
        handshakeDone = true
        // start counts only after the handshake passes: accept only means the socket connected, and the session is usable only now.
        configuration.log("ipc.session start side=helper", .notice)
        let capabilities = capabilitiesSnapshot()
        lastCapabilities = capabilities
        await respond(.success(
            id: request.id,
            result: DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCHelloAck(capabilities: capabilities))
        ))
        startPumps()
        return true
    }

    // MARK: - Op dispatch

    private func dispatch(_ request: DeviceRuntimeIPCRequest) async {
        guard pendingRequests < configuration.maximumPendingRequests else {
            await respond(.failure(id: request.id, error: DeviceRuntimeIPCError(code: .capacityExceeded)))
            return
        }
        pendingRequests += 1
        Task.detached(priority: .userInitiated) { [weak self] in
            await self?.run(request)
        }
    }

    private func run(_ request: DeviceRuntimeIPCRequest) async {
        defer { pendingRequests = max(0, pendingRequests - 1) }
        guard let op = DeviceRuntimeIPCOp(rawValue: request.op) else {
            await respond(.failure(id: request.id, error: DeviceRuntimeIPCError(code: .unknownOp, detail: request.op)))
            return
        }
        do {
            let result = try await execute(op, args: request.args)
            await respond(.success(id: request.id, result: result))
        } catch let error as DeviceRuntimeIPCGlueError {
            await respond(.failure(id: request.id, error: DeviceRuntimeIPCError(
                code: .invalidPayload, detail: String(describing: error))))
        } catch {
            await respond(.failure(id: request.id, error: DeviceRuntimeIPCErrorMapping.error(for: error)))
        }
    }

    // MARK: - Reverse requests (helper → host)

    /// CLI control surface forwarding entry: the helper serves the CLI socket on the original fixed path, and the business handler
    /// is on the host App side (Application layer); requests are delivered in reverse through this method over the control channel.
    /// Throws `DeviceRuntimeIPCError` (connClosed / timeout) when the host is not connected or times out.
    public func sendRequestToHost(
        _ op: DeviceRuntimeIPCOp, args: Data?, timeout: TimeInterval
    ) async throws -> Data? {
        guard let sender else {
            throw DeviceRuntimeIPCError(code: .connClosed)
        }
        let id = UUID()
        let request = DeviceRuntimeIPCRequest(id: id, op: op.rawValue, args: args)
        return try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask { [weak self] in
                try await self?.awaitHostResponse(id: id, request: request, sender: sender)
            }
            group.addTask { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(timeout))
                } catch {
                    return nil
                }
                await self?.cancelReversePending(id: id)
                throw DeviceRuntimeIPCError(code: .timeout)
            }
            let result = try await group.next()
            group.cancelAll()
            return result ?? nil
        }
    }

    private func awaitHostResponse(
        id: UUID, request: DeviceRuntimeIPCRequest, sender: DeviceRuntimeIPCSender
    ) async throws -> Data? {
        let response: DeviceRuntimeIPCResponse = try await withCheckedThrowingContinuation { continuation in
            reversePending[id] = continuation
            Task { await sender.enqueueControlRequest(request) }
        }
        guard response.ok else {
            throw response.error ?? DeviceRuntimeIPCError(code: .connClosed)
        }
        return response.result
    }

    private func cancelReversePending(id: UUID) {
        if let continuation = reversePending.removeValue(forKey: id) {
            continuation.resume(throwing: DeviceRuntimeIPCError(code: .timeout))
        }
    }

    private func failReversePending() {
        for continuation in reversePending.values {
            continuation.resume(throwing: DeviceRuntimeIPCError(code: .connClosed))
        }
        reversePending.removeAll()
    }

    private func execute(_ op: DeviceRuntimeIPCOp, args: Data?) async throws -> Data? {
        switch op {
        case .runtimeStart:
            await ports.runtime.start()
            return nil
        case .runtimeStop:
            await ports.runtime.stop()
            return nil
        case .runtimeSendInputCommand:
            try await ports.runtime.sendInputCommand(
                DeviceRuntimeIPCJSON.decode(ScreenInputEventKind.self, from: args))
            return nil
        case .runtimeSendHostDisplayState:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCSendHostDisplayStateArgs.self, from: args)
            try await ports.sendHostDisplayState(wire.state, wire.expectedGeneration)
            return nil
        case .runtimeSendUserActionResult:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCSendUserActionResultArgs.self, from: args)
            try await ports.runtime.sendUserActionResult(wire.result, expectedGeneration: wire.expectedGeneration)
            return nil
        case .runtimeSendOtherDictationResult:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCSendOtherDictationResultArgs.self, from: args)
            try await ports.runtime.sendOtherDictationResult(
                wire.result, expectedGeneration: wire.expectedGeneration)
            return nil
        case .runtimeSendRecordingState:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCSendRecordingStateArgs.self, from: args)
            try await ports.sendRecordingState(wire.state, wire.expectedGeneration)
            return nil
        case .projectionCurrentProjectionContext:
            let generation = try DeviceRuntimeIPCJSON.decode(EndpointBindingGeneration.self, from: args)
            let context = ports.projection.currentProjectionContext(expectedGeneration: generation)
            return context.map { DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCProjectionContextWire($0)) }
        case .projectionPublishProjection:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCPublishProjectionArgs.self, from: args)
            // The binding identity is rebuilt from the server's current source of truth (source is the identity of the transport's internal connection
            // object and does not cross the wire); a wire sessionID + generation that does not match the current one is treated
            // as expired, and the fenced write check stays entirely inside the helper.
            guard let fresh = ports.projection.currentProjectionContext(
                expectedGeneration: EndpointBindingGeneration(rawValue: wire.context.generation)),
                fresh.binding.sessionID == wire.context.sessionID else {
                return DeviceRuntimeIPCJSON.encode(DisplayProjectionReceipt.unavailable)
            }
            let receipt = await ports.projection.publishProjection(wire.frames, context: fresh)
            return DeviceRuntimeIPCJSON.encode(receipt)
        case .pluginDisplayStartSession:
            try await ports.pluginDisplay.startSession()
            return nil
        case .pluginDisplaySubmitFrame:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCPluginDisplaySubmitFrameArgs.self, from: args)
            try await ports.pluginDisplay.submitFrame(jpeg: wire.jpeg)
            return nil
        case .pluginDisplayStopSession:
            await ports.pluginDisplay.stopSession()
            return nil
        case .settingsSendSettingsCommand:
            try await ports.settings.sendSettingsCommand(
                DeviceRuntimeIPCJSON.decode(ScreenSettingsCommand.self, from: args))
            return nil
        case .settingsUploadSoundAsset:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCUploadSoundAssetArgs.self, from: args)
            try await ports.settings.uploadSoundAsset(slot: wire.slot, pcm: wire.pcm, requestID: wire.requestID)
            return nil
        case .settingsClearSoundAsset:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCClearSoundAssetArgs.self, from: args)
            try await ports.settings.clearSoundAsset(slot: wire.slot, requestID: wire.requestID)
            return nil
        case .debugQueryRunningFirmwareHealth:
            return DeviceRuntimeIPCJSON.encode(try await ports.debug.queryRunningFirmwareHealth())
        case .debugQueryRunningFirmwareVersion:
            return DeviceRuntimeIPCJSON.encode(try await ports.debug.queryRunningFirmwareVersion())
        case .debugSendInputCommand:
            try await ports.debug.sendInputCommand(
                DeviceRuntimeIPCJSON.decode(ScreenInputEventKind.self, from: args))
            return nil
        case .debugInspectScreenDebug:
            return DeviceRuntimeIPCJSON.encode(try await ports.debug.inspectScreenDebug())
        case .debugReadTXBattery:
            return DeviceRuntimeIPCJSON.encode(try await ports.debug.readTXBattery())
        case .debugRequestInputDiagnostics:
            try await ports.requestInputDiagnostics()
            return nil
        case .debugRequestBoardLED:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCRequestBoardLEDArgs.self, from: args)
            return DeviceRuntimeIPCJSON.encode(try await ports.requestBoardLED(wire.enabled))
        case .maintenanceAcquireSession:
            let session = try await ports.maintenance.acquireFirmwareUpdateSession()
            let sessionId = UUID().uuidString
            startFirmwareSessionPump(sessionId: sessionId, session: session)
            return DeviceRuntimeIPCJSON.encode(sessionId)
        case .maintenanceInspectCurrentDevice:
            return DeviceRuntimeIPCJSON.encode(try await ports.maintenance.inspectCurrentDevice())
        case .maintenanceRestartCurrentDevice:
            try await ports.maintenance.restartCurrentDevice()
            return nil
        case .maintenanceQueryRunningFirmwareVersion:
            return DeviceRuntimeIPCJSON.encode(try await ports.maintenance.queryRunningFirmwareVersion())
        case .maintenanceQueryControllerUSB:
            return DeviceRuntimeIPCJSON.encode(try await ports.maintenance.queryControllerUSBStatus())
        case .maintenanceQueryMicStatus:
            let target = try DeviceRuntimeIPCJSON.decode(DeviceFirmwareTarget.self, from: args)
            return DeviceRuntimeIPCJSON.encode(try await ports.maintenance.queryMicFirmwareStatus(target: target))
        case .otaSessionSendRequest:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCOTASendRequestArgs.self, from: args)
            guard let entry = otaSessions[wire.sessionId] else {
                throw DeviceRuntimeIPCGlueError.invalidArgs
            }
            try await entry.session.send(wire.request)
            return nil
        case .otaSessionSendDebugCommand:
            let wire = try DeviceRuntimeIPCJSON.decode(DeviceRuntimeIPCOTASendDebugCommandArgs.self, from: args)
            guard let entry = otaSessions[wire.sessionId] else {
                throw DeviceRuntimeIPCGlueError.invalidArgs
            }
            try await entry.session.send(debugCommand: wire.command)
            return nil
        case .otaSessionRelease:
            let sessionId = try DeviceRuntimeIPCJSON.decode(String.self, from: args)
            guard let entry = otaSessions.removeValue(forKey: sessionId) else {
                throw DeviceRuntimeIPCGlueError.invalidArgs
            }
            entry.pump.cancel()
            await entry.session.release()
            return nil
        case .cliScreenOta, .cliScreenDebug:
            // The reverse-request family is initiated only by the helper (sendRequestToHost); receiving it in the host → helper direction is a protocol violation.
            throw DeviceRuntimeIPCGlueError.invalidArgs
        }
    }

    // MARK: - Stream forwarding

    private func startPumps() {
        let runtime = ports.runtime
        let projection = ports.projection
        let settings = ports.settings
        let inputDiagnostics = ports.inputDiagnostics
        let pluginInputEvents = ports.pluginInputEvents
        let displayChannelStates = ports.displayChannelStates
        pumpTasks = [
            Task.detached(priority: .high) { [weak self] in
                for await state in runtime.connectionStates {
                    await self?.forwardEvent(.connectionStates, DeviceRuntimeIPCJSON.encode(state))
                    await self?.refreshCapabilities()
                }
            },
            Task.detached(priority: .high) { [weak self] in
                for await observation in runtime.inboundEvents {
                    await self?.forwardEvent(.inboundEvents, DeviceRuntimeIPCJSON.encode(observation))
                }
            },
            Task.detached(priority: .high) { [weak self] in
                for await result in projection.snapshotResults {
                    await self?.forwardEvent(.projectionResults, DeviceRuntimeIPCJSON.encode(result))
                }
            },
            Task.detached(priority: .high) { [weak self] in
                for await response in settings.settingsResponses {
                    await self?.forwardEvent(.settingsResponses, DeviceRuntimeIPCJSON.encode(response))
                }
            },
            Task.detached(priority: .high) { [weak self] in
                for await observation in inputDiagnostics {
                    await self?.forwardEvent(.inputDiagnostics, DeviceRuntimeIPCJSON.encode(observation))
                }
            },
            Task.detached(priority: .high) { [weak self] in
                for await event in pluginInputEvents {
                    await self?.forwardEvent(.pluginInputEvents, DeviceRuntimeIPCJSON.encode(event))
                }
            },
            Task.detached(priority: .high) { [weak self] in
                for await channel in displayChannelStates {
                    await self?.forwardEvent(.displayChannelStates, DeviceRuntimeIPCJSON.encode(channel))
                }
            },
        ]
    }

    private func startFirmwareSessionPump(sessionId: String, session: any FirmwareMaintenanceSession) {
        let pump = Task.detached(priority: .high) { [weak self] in
            for await event in session.events {
                await self?.forwardEvent(
                    .firmwareSessionEvents,
                    DeviceRuntimeIPCJSON.encode(DeviceRuntimeIPCFirmwareSessionEventWire(
                        sessionId: sessionId, event: event)))
            }
        }
        otaSessions[sessionId] = (session, pump)
    }

    private func forwardEvent(_ stream: DeviceRuntimeIPCStream, _ payload: Data) async {
        await sender?.enqueueEvent(stream, payload: payload)
    }

    /// The capability snapshot is recomputed with the connection state; it is sent down only when it changes (latest-wins).
    private func refreshCapabilities() async {
        let snapshot = capabilitiesSnapshot()
        guard snapshot != lastCapabilities else { return }
        lastCapabilities = snapshot
        await forwardEvent(.capabilities, DeviceRuntimeIPCJSON.encode(snapshot))
    }

    private func capabilitiesSnapshot() -> DeviceRuntimeIPCCapabilities {
        DeviceRuntimeIPCCapabilities(
            supportsFragmentation: ports.runtime.supportsFragmentation,
            supportsBidirectionalEvents: ports.runtime.supportsBidirectionalEvents,
            hasCurrentProjectionBinding: ports.projection.hasCurrentProjectionBinding
        )
    }

    private func respond(_ response: DeviceRuntimeIPCResponse) async {
        await sender?.enqueueControl(response)
    }

    // MARK: - socket

    private func teardown(closeListen: Bool) async {
        let onEnd = configuration.onSessionEnd
        switch phase {
        case .listening(let listenFD, let acceptTask):
            acceptTask.cancel()
            Darwin.close(listenFD)
            unlink(configuration.socketPath)
        case .session(let fd, let readerTask):
            readerTask.cancel()
            Darwin.close(fd)
            unlink(configuration.socketPath)
        case .idle, .stopped:
            if closeListen { unlink(configuration.socketPath) }
        }
        for pump in pumpTasks { pump.cancel() }
        pumpTasks = []
        for (_, entry) in otaSessions {
            entry.pump.cancel()
            await entry.session.release()
        }
        otaSessions = [:]
        handshakeDone = false
        pendingRequests = 0
        lastCapabilities = nil
        failReversePending()
        await sender?.close()
        sender = nil
        phase = .stopped
        if let onEnd {
            await onEnd()
        }
    }

    private func makeListeningSocket(at path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw DeviceRuntimeIPCServerError.socketFailed(errno)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maximumPathBytes = MemoryLayout<sockaddr_un>.size - MemoryLayout<sa_family_t>.size - 1
        guard !pathBytes.isEmpty, pathBytes.count <= maximumPathBytes else {
            Darwin.close(descriptor)
            throw DeviceRuntimeIPCServerError.socketFailed(ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: pathBytes)
        }
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(descriptor)
            throw DeviceRuntimeIPCServerError.bindFailed(errno)
        }
        chmod(path, 0o600)
        guard listen(descriptor, 1) == 0 else {
            Darwin.close(descriptor)
            unlink(path)
            throw DeviceRuntimeIPCServerError.listenFailed(errno)
        }
        return descriptor
    }

    /// Accepted connection: blocking mode + write timeout + NOSIGPIPE; no read timeout is set (the connection lifecycle is decided by the host).
    private nonisolated static func configureAcceptedSocket(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
        var nosigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
}

public enum DeviceRuntimeIPCServerError: Error, Equatable {
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
}
