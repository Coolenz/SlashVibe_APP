import Foundation
import Network
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// PluginLink WebSocket server: binds 127.0.0.1 with a system-assigned port, and completes
/// hello authentication by plugin token (ADR 0007 decision 1 -- WebSocket was chosen because all three ends have ready-made clients and built-in framing;
/// authentication uses the token, not process identity).
/// Disconnect detection does not use WS ping control frames: a process exit is reported through DevicePluginExitEvent, the socket reports .cancelled immediately as the
/// process closes, and a reconnect of the same plugin is then covered by supersede. A hung process is found by the application-layer
/// heartbeat (plugin-link-v1 "Lifecycle messages"): after ready it sends `ping` periodically, and a `pong` timeout
/// emits a heartbeatTimedOut event -- control frames are answered automatically by the WebSocket library, so they are answered even when the plugin's event loop
/// is stuck; the application-layer pong must be handled by the plugin itself.
/// Session rules (plugin-link-v1 "Connection and handshake"): the first frame must be hello; a connection that has not passed
/// authentication is closed if not completed within 5 s; a new connection of the same plugin supersedes the old one (closing the old connection does not emit a
/// closed event, to avoid knocking the new connection's phase back to disconnected).
/// Message dispatch after the handshake (plugin-link-v1 "Message catalog"): after ready, text
/// display control messages, mic subscription control and binary `0x01` pixel frames are forwarded to the coordinator / composition root
/// for judgment; frame structure validation and timing arbitration are not in this server -- it only recognizes wire mechanics (the mic subscription surface is fully
/// idempotent and likewise purely forwarded). Business messages that arrive before ready and everything that arrives after the host has sent `shutdown`
/// are blocked here.
/// Frame event stream bufferingNewest(1): keeps only the latest frame (latest-wins).
public actor DevicePluginLinkServer: DevicePluginLinkServerPort {
    public struct Configuration: Sendable, Equatable {
        public var helloTimeoutSeconds: TimeInterval = 5
        /// Period of `ping` sent after ready.
        public var heartbeatIntervalSeconds: TimeInterval = 5
        /// Upper limit for each `ping` to wait for `pong`; on timeout heartbeatTimedOut is emitted.
        public var heartbeatTimeoutSeconds: TimeInterval = 5

        public init(
            helloTimeoutSeconds: TimeInterval = 5,
            heartbeatIntervalSeconds: TimeInterval = 5,
            heartbeatTimeoutSeconds: TimeInterval = 5
        ) {
            self.helloTimeoutSeconds = helloTimeoutSeconds
            self.heartbeatIntervalSeconds = heartbeatIntervalSeconds
            self.heartbeatTimeoutSeconds = heartbeatTimeoutSeconds
        }
    }

    private struct Session {
        let connection: NWConnection
        var pluginID: String?
        let helloDeadline: Task<Void, Never>
        /// Downlink admission of microphone audio, living and dying with the connection.
        var micAdmission = PluginLinkMicAdmission()
        /// The plugin has sent ready: the admission precondition for business messages and heartbeats.
        var isReady = false
        /// The host has sent shutdown: from then on everything arriving on this connection is discarded.
        var shutdownSent = false
        /// The heartbeat has timed out: a hung connection no longer receives, no longer counts heartbeats, and the process is ended by process management.
        var heartbeatFailed = false
        var heartbeat: Heartbeat?
    }

    /// Heartbeat after ready: sends ping periodically; at most one ping is waiting for pong at any time.
    private struct Heartbeat {
        let pinger: Task<Void, Never>
        var pongDeadline: Task<Void, Never>?
        var pongGeneration = 0
        var isAwaitingPong = false
    }

    /// Network framework objects are not annotated Sendable but are thread-safe (can be called on any queue); NW callbacks
    /// always unpack Sendable values on the queue before entering the actor, and the only exception is that the connection object
    /// itself must be handed to the actor -- through this wrapper, once inside the actor it is again protected by actor isolation.
    private struct ConnectionBox: @unchecked Sendable {
        let connection: NWConnection
    }

    private enum ListenerSnapshot: Sendable {
        case ready(port: UInt16?)
        case waiting(String)
        case failed(String)
        case cancelled
        /// Transient states such as setup; @unknown default also goes here and is not treated as terminal.
        case transient
    }

    private enum ConnectionSnapshot: Sendable {
        case ready
        case waiting(String)
        case failed(String)
        case cancelled
        /// Transient states such as setup / preparing; @unknown default also goes here and is not treated as terminal.
        case transient
    }

    /// NWProtocolWebSocket.Opcode is not annotated Sendable; it is first mapped to this enum on the queue before entering the actor.
    private enum FrameKind: Sendable {
        case text
        case close
        case other
    }

    private static let queue = DispatchQueue(label: "com.slashvibe.desktop.devicePlugin.linkServer")
    /// Interval (in frames) of the evidence line for microphone candidate replacement.
    private static let micConflationLogInterval = 50

    private let configuration: Configuration
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// Token table (token → plugin id): minted per plugin at admit, per host run, not persisted.
    private var tokens: [String: String] = [:]
    private var tokenByPlugin: [String: String] = [:]
    private var listener: NWListener?
    private var boundPort: UInt16?
    private var pendingStart: CheckedContinuation<UInt16, any Error>?
    private var sessions: [ObjectIdentifier: Session] = [:]
    private var activeByPlugin: [String: ObjectIdentifier] = [:]
    /// Connection event subscribers: each subscriber gets an independent stream (one each for orchestration, on-screen display and microphone intake).
    private var connectionContinuations: [UUID: AsyncStream<DevicePluginConnectionEvent>.Continuation] = [:]
    private let controlContinuation: AsyncStream<DevicePluginControlEvent>.Continuation
    public let controlEvents: AsyncStream<DevicePluginControlEvent>
    private let frameContinuation: AsyncStream<DevicePluginFrameEvent>.Continuation
    public let frameEvents: AsyncStream<DevicePluginFrameEvent>
    private let micContinuation: AsyncStream<DeviceMicCommandEvent>.Continuation
    public let micEvents: AsyncStream<DeviceMicCommandEvent>
    private let speakerPCMContinuation: AsyncStream<DevicePluginSpeakerPCMEvent>.Continuation
    public let speakerPCMEvents: AsyncStream<DevicePluginSpeakerPCMEvent>
    nonisolated private let pageContinuation: AsyncStream<DevicePluginPageEvent>.Continuation
    public nonisolated let pageEvents: AsyncStream<DevicePluginPageEvent>
    nonisolated private let viewContinuation: AsyncStream<DevicePluginViewEvent>.Continuation
    public nonisolated let viewEvents: AsyncStream<DevicePluginViewEvent>

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        (controlEvents, controlContinuation) = AsyncStream.makeStream(of: DevicePluginControlEvent.self)
        (frameEvents, frameContinuation) = AsyncStream.makeStream(
            of: DevicePluginFrameEvent.self,
            bufferingPolicy: .bufferingNewest(1))
        (micEvents, micContinuation) = AsyncStream.makeStream(of: DeviceMicCommandEvent.self)
        // PCM is a sequential stream (not latest-wins): the buffer preserves order; overshoot is absorbed by the bounded buffer at the speaker output, and this stream does not drop.
        (speakerPCMEvents, speakerPCMContinuation) = AsyncStream.makeStream(
            of: DevicePluginSpeakerPCMEvent.self,
            bufferingPolicy: .unbounded)
        // Page messages preserve order; the component tree and pixel frames are both screen snapshots, latest-wins.
        (pageEvents, pageContinuation) = AsyncStream.makeStream(
            of: DevicePluginPageEvent.self, bufferingPolicy: .bufferingNewest(256))
        (viewEvents, viewContinuation) = AsyncStream.makeStream(
            of: DevicePluginViewEvent.self, bufferingPolicy: .bufferingNewest(1))
    }

    public func start() async throws(DevicePluginLinkServerError) -> UInt16 {
        if let boundPort {
            return boundPort
        }
        let webSocketOptions = NWProtocolWebSocket.Options()
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocketOptions, at: 0)
        // Bind loopback only; the port is assigned by the system and fetched from listener.port after ready.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.allowLocalEndpointReuse = true
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw .listenFailed(String(describing: error))
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            let snapshot: ListenerSnapshot
            switch state {
            case .ready: snapshot = .ready(port: listener.port?.rawValue)
            case .setup: snapshot = .transient
            case .waiting(let error): snapshot = .waiting(String(describing: error))
            case .failed(let error): snapshot = .failed(String(describing: error))
            case .cancelled: snapshot = .cancelled
            @unknown default: snapshot = .transient
            }
            Task { await self?.handleListenerState(snapshot) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(ConnectionBox(connection: connection).connection) }
        }
        listener.start(queue: Self.queue)
        do {
            // The body that registers the continuation executes synchronously, and listener callbacks are queued through Task,
            // so they cannot barge into the actor before pendingStart is set.
            let port = try await withCheckedThrowingContinuation { continuation in
                self.pendingStart = continuation
            }
            return port
        } catch {
            throw DevicePluginLinkServerError.listenFailed(String(describing: error))
        }
    }

    public func makeConnectionEventsStream() -> AsyncStream<DevicePluginConnectionEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            connectionContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeConnectionContinuation(id) }
            }
        }
    }

    private func removeConnectionContinuation(_ id: UUID) {
        connectionContinuations.removeValue(forKey: id)
    }

    private func emitConnection(_ event: DevicePluginConnectionEvent) {
        for continuation in connectionContinuations.values {
            continuation.yield(event)
        }
    }

    /// Issues an access point for one launch: mints a new token, and the token of the previous launch with the same id is invalidated.
    public func admit(pluginID: String) -> DevicePluginLinkEndpoint? {
        guard let boundPort else { return nil }
        if let previous = tokenByPlugin[pluginID] {
            tokens.removeValue(forKey: previous)
        }
        let token = Self.makeToken()
        tokens[token] = pluginID
        tokenByPlugin[pluginID] = token
        return DevicePluginLinkEndpoint(webSocketURL: "ws://127.0.0.1:\(boundPort)/", token: token)
    }

    /// The token is invalidated and the active connection is disconnected (uninstall and same-id replacement): the closed event is still emitted, and the coordinator side
    /// ignores it because the plugin has been unregistered.
    public func revoke(pluginID: String) {
        if let token = tokenByPlugin.removeValue(forKey: pluginID) {
            tokens.removeValue(forKey: token)
        }
        guard let identity = activeByPlugin[pluginID] else { return }
        closeSession(identity)
    }

    public func stop() {
        if let pendingStart {
            self.pendingStart = nil
            pendingStart.resume(throwing: DevicePluginLinkServerError.listenFailed("server stopped before ready"))
        }
        // Remove the handler before cancel: the stateUpdateHandler closure strongly holds the object itself,
        // and not removing it would make a self-retaining cycle.
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        boundPort = nil
        for session in sessions.values {
            closeSession(ObjectIdentifier(session.connection))
        }
        for continuation in connectionContinuations.values {
            continuation.finish()
        }
        connectionContinuations.removeAll()
        controlContinuation.finish()
        frameContinuation.finish()
        micContinuation.finish()
        speakerPCMContinuation.finish()
        pageContinuation.finish()
        viewContinuation.finish()
    }

    // MARK: - Listener state

    private func handleListenerState(_ snapshot: ListenerSnapshot) {
        switch snapshot {
        case .ready(let port):
            guard let port else {
                resolvePendingStart(.failure(DevicePluginLinkServerError.listenFailed("listener ready without a port")))
                return
            }
            boundPort = port
            resolvePendingStart(.success(port))
        case .waiting(let detail):
            SlashVibeLog.log("pluginLink.listener waiting detail=\(detail)", category: .devicePlugin, level: .debug)
        case .failed(let detail):
            SlashVibeLog.log("pluginLink.listener failed detail=\(detail)", category: .devicePlugin, level: .error)
            resolvePendingStart(.failure(DevicePluginLinkServerError.listenFailed(detail)))
        case .cancelled:
            resolvePendingStart(.failure(DevicePluginLinkServerError.listenFailed("listener cancelled")))
        case .transient:
            break
        }
    }

    private func resolvePendingStart(_ result: Result<UInt16, DevicePluginLinkServerError>) {
        guard let pendingStart else { return }
        self.pendingStart = nil
        switch result {
        case .success(let port): pendingStart.resume(returning: port)
        case .failure(let error): pendingStart.resume(throwing: error)
        }
    }

    // MARK: - Connections and sessions

    private func accept(_ connection: NWConnection) {
        guard listener != nil else {
            connection.cancel()
            return
        }
        let timeoutSeconds = configuration.helloTimeoutSeconds
        let identity = ObjectIdentifier(connection)
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            await self?.handleHelloTimeout(identity)
        }
        sessions[identity] = Session(connection: connection, pluginID: nil, helloDeadline: deadline)
        connection.stateUpdateHandler = { [weak self] state in
            let snapshot: ConnectionSnapshot
            switch state {
            case .ready: snapshot = .ready
            case .setup, .preparing: snapshot = .transient
            case .waiting(let error): snapshot = .waiting(String(describing: error))
            case .failed(let error): snapshot = .failed(String(describing: error))
            case .cancelled: snapshot = .cancelled
            @unknown default: snapshot = .transient
            }
            Task { await self?.handleConnectionState(ConnectionBox(connection: connection).connection, snapshot: snapshot) }
        }
        connection.start(queue: Self.queue)
        receiveNext(identity)
    }

    private func handleHelloTimeout(_ identity: ObjectIdentifier) {
        guard let session = sessions[identity], session.pluginID == nil else { return }
        SlashVibeLog.log("pluginLink.session hello timeout", category: .devicePlugin, level: .debug)
        session.connection.cancel()
    }

    private func handleConnectionState(_ connection: NWConnection, snapshot: ConnectionSnapshot) {
        switch snapshot {
        case .ready:
            break
        case .waiting(let detail):
            SlashVibeLog.log("pluginLink.connection waiting detail=\(detail)", category: .devicePlugin, level: .debug)
        case .failed, .cancelled:
            closeSession(ObjectIdentifier(connection))
        case .transient:
            break
        }
    }

    private func closeSession(_ identity: ObjectIdentifier) {
        guard var session = sessions.removeValue(forKey: identity) else { return }
        session.helloDeadline.cancel()
        stopHeartbeat(&session)
        session.connection.stateUpdateHandler = nil
        session.connection.cancel()
        // The old connection that was superseded is silently cleaned up here: activeByPlugin already points to the new connection, and no closed is emitted.
        if let pluginID = session.pluginID, activeByPlugin[pluginID] == identity {
            activeByPlugin.removeValue(forKey: pluginID)
            emitConnection(.closed(pluginID: pluginID))
        }
    }

    private func receiveNext(_ identity: ObjectIdentifier) {
        guard let connection = sessions[identity]?.connection else { return }
        connection.receiveMessage { [weak self] data, context, _, error in
            // Unpack Sendable values on the queue first: ContentContext / NWError / Opcode do not cross isolation.
            let opcode = (context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata)?.opcode
            let frameKind: FrameKind
            switch opcode {
            case .text: frameKind = .text
            case .close: frameKind = .close
            default: frameKind = .other
            }
            let errorDescription = error.map { String(describing: $0) }
            Task { await self?.handleMessage(identity, data: data, frameKind: frameKind, errorDescription: errorDescription) }
        }
    }

    private func handleMessage(
        _ identity: ObjectIdentifier,
        data: Data?,
        frameKind: FrameKind,
        errorDescription: String?
    ) {
        // Transport-layer errors are wrapped up by the connection state callback; no protocol handling here.
        if errorDescription != nil { return }
        guard let session = sessions[identity] else { return }
        // Client-initiated close (close control frame): only session wrap-up, not recorded as a protocol violation.
        if frameKind == .close {
            closeSession(identity)
            return
        }
        // A receiveMessage with no data and no error is NW's connection-termination delivery (such as the plugin process being killed),
        // not a frame sent by the plugin, and likewise only wrap-up.
        guard let data else {
            closeSession(identity)
            return
        }
        // Plugin → host messages after the handshake: display control and pixel frames go to the coordinator for judgment, the rest
        // disconnect as protocol violations (plugin-link-v1 "Message catalog").
        if session.pluginID != nil {
            handlePostAuth(session: session, identity: identity, data: data, frameKind: frameKind)
            return
        }
        guard frameKind == .text else {
            reject(session, code: .invalidMessage, message: "expected a JSON text frame")
            return
        }
        let message: PluginLinkMessage
        do {
            message = try decoder.decode(PluginLinkMessage.self, from: data)
        } catch {
            reject(session, code: .invalidMessage, message: String(describing: error))
            return
        }
        guard case .hello(let hello) = message else {
            reject(session, code: .invalidMessage, message: "first frame must be hello")
            return
        }
        if hello.protocolVersion != PluginLinkHello.protocolVersion {
            if let pluginID = tokens[hello.token] {
                emitProtocolError(pluginID, "unsupportedVersion: server supports protocolVersion \(PluginLinkHello.protocolVersion), got \(hello.protocolVersion)")
            }
            reject(
                session,
                code: .unsupportedVersion,
                message: "server supports protocolVersion \(PluginLinkHello.protocolVersion), got \(hello.protocolVersion)")
            return
        }
        guard let pluginID = tokens[hello.token] else {
            reject(session, code: .unauthorized, message: "token is not valid for this host run")
            return
        }
        authenticate(session: session, identity: identity, pluginID: pluginID)
    }

    private func authenticate(session: Session, identity: ObjectIdentifier, pluginID: String) {
        guard sessions[identity] != nil else { return }
        sessions[identity]?.pluginID = pluginID
        // Take the slot first, then close the old connection: the superseded old connection does not emit closed in closeSession because activeByPlugin
        // has already changed hands.
        if let previous = activeByPlugin[pluginID], previous != identity {
            sessions[previous]?.connection.cancel()
        }
        activeByPlugin[pluginID] = identity
        send(
            .helloAck(PluginLinkHelloAck(capabilities: [
                PluginLinkHelloAck.capabilityDisplay,
                PluginLinkHelloAck.capabilityInput,
                PluginLinkHelloAck.capabilityMic,
                PluginLinkHelloAck.capabilitySpeaker,
                PluginLinkHelloAck.capabilityPage,
                PluginLinkHelloAck.capabilityView,
            ])),
            on: session.connection)
        emitConnection(.connected(pluginID: pluginID))
        SlashVibeLog.log("pluginLink.session connected plugin=\(pluginID)", category: .devicePlugin, level: .info)
        receiveNext(identity)
    }

    private func handlePostAuth(
        session: Session,
        identity: ObjectIdentifier,
        data: Data,
        frameKind: FrameKind
    ) {
        guard let pluginID = session.pluginID else { return }
        // The host has sent shutdown, or this connection's heartbeat has timed out: everything arriving is discarded and reading no longer continues.
        // In both cases the process is ended by process management, and the connection closes with the process.
        guard !session.shutdownSent, !session.heartbeatFailed else { return }
        switch frameKind {
        case .text:
            let message: PluginLinkMessage
            do {
                message = try decoder.decode(PluginLinkMessage.self, from: data)
            } catch {
                reject(session, code: .invalidMessage, message: String(describing: error))
                return
            }
            switch message {
            case .ready:
                // The first ready on each connection brings the connection to ready; a repeated ready carries no new information,
                // is ignored, and is not reported again.
                if !session.isReady {
                    markReady(identity, pluginID: pluginID)
                }
            case .pong:
                // A pong only answers an in-flight ping. A pong received when no answer is awaited is ignored directly:
                // it cannot mask a hang (a hung process does not reply pong at all) and is not worth a disconnect.
                if session.heartbeat?.isAwaitingPong == true {
                    notePong(identity)
                }
            case .displayStart(let payload):
                guard ensureReady(session) else { return }
                controlContinuation.yield(.displayStartRequested(pluginID: pluginID, fps: payload.fps))
            case .displayStop:
                guard ensureReady(session) else { return }
                controlContinuation.yield(.displayStopRequested(pluginID: pluginID))
            case .micSubscribe(let payload):
                // The subscription surface is fully idempotent (plugin-link-v1 "Audio channel"): the server only forwards,
                // and the source of truth and arbitration are in the host admission coordinator.
                guard ensureReady(session) else { return }
                micContinuation.yield(.subscribeRequested(pluginID: pluginID, origin: payload.source))
            case .micUnsubscribe:
                guard ensureReady(session) else { return }
                micContinuation.yield(.unsubscribeRequested(pluginID: pluginID))
            case .pagePost(let payload):
                pageContinuation.yield(.pagePost(
                    pluginID: pluginID, data: DevicePluginViewParser.value(from: payload.data)))
            case .badge(let payload):
                let text = payload.text.flatMap { $0.isEmpty ? nil : String($0.prefix(PluginLinkBadge.maximumLength)) }
                pageContinuation.yield(.badge(pluginID: pluginID, text: text))
            case .displayView(let payload):
                do {
                    viewContinuation.yield(DevicePluginViewEvent(
                        pluginID: pluginID, view: try DevicePluginViewParser.view(from: payload.tree)))
                } catch {
                    // A component tree content error is a payload-level error: the reply frame is rejected and the connection stays (same as a bad pixel frame).
                    SlashVibeLog.log(
                        "pluginLink.view rejected plugin=\(pluginID) detail=\(error.message)",
                        category: .devicePlugin, level: .warning)
                    send(.displayFrameRejected(PluginLinkDisplayFrameRejected(reason: .invalidView)),
                         on: session.connection)
                    emitProtocolError(pluginID, "displayFrameRejected invalidView: \(error.message)")
                }
            default:
                reject(session, code: .invalidMessage, message: "unexpected message after hello")
                return
            }
        case .other:
            guard let op = data.first else {
                reject(session, code: .invalidMessage, message: "empty binary frame")
                return
            }
            guard ensureReady(session) else { return }
            if op == PluginLinkBinaryOp.displayFrame {
                frameContinuation.yield(DevicePluginFrameEvent(pluginID: pluginID, jpeg: data.dropFirst()))
            } else if op == PluginLinkBinaryOp.speakerPCM {
                speakerPCMContinuation.yield(
                    DevicePluginSpeakerPCMEvent(pluginID: pluginID, pcm: data.dropFirst()))
            } else {
                reject(session, code: .invalidMessage, message: "unknown binary op \(op)")
                return
            }
        case .close:
            closeSession(identity)
            return
        }
        // Valid messages are forwarded and then fall through to here to keep reading; an early exit happens only on the disconnect paths (reject / close),
        // and exiting early without continuing to read would make the host process only the first frame of each connection.
        receiveNext(identity)
    }

    /// Admission precondition for business messages: the connection is ready (plugin-link-v1 "Lifecycle messages"). If not ready,
    /// it disconnects with invalidMessage and returns false.
    private func ensureReady(_ session: Session) -> Bool {
        guard session.isReady else {
            reject(session, code: .invalidMessage, message: "business message before ready")
            return false
        }
        return true
    }

    // MARK: - Lifecycle messages

    private func markReady(_ identity: ObjectIdentifier, pluginID: String) {
        guard var session = sessions[identity] else { return }
        session.isReady = true
        startHeartbeat(&session, identity: identity)
        sessions[identity] = session
        emitConnection(.ready(pluginID: pluginID))
        SlashVibeLog.log("pluginLink.session ready plugin=\(pluginID)", category: .devicePlugin, level: .info)
    }

    private func startHeartbeat(_ session: inout Session, identity: ObjectIdentifier) {
        let interval = configuration.heartbeatIntervalSeconds
        let pinger = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.sendPing(identity)
            }
        }
        session.heartbeat = Heartbeat(pinger: pinger)
    }

    private func stopHeartbeat(_ session: inout Session) {
        session.heartbeat?.pinger.cancel()
        session.heartbeat?.pongDeadline?.cancel()
        session.heartbeat = nil
    }

    private func sendPing(_ identity: ObjectIdentifier) {
        guard var session = sessions[identity], session.isReady, !session.shutdownSent,
              var heartbeat = session.heartbeat, !heartbeat.isAwaitingPong
        else { return }
        heartbeat.isAwaitingPong = true
        heartbeat.pongGeneration += 1
        let generation = heartbeat.pongGeneration
        let timeout = configuration.heartbeatTimeoutSeconds
        heartbeat.pongDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            await self?.handlePongTimeout(identity, generation: generation)
        }
        session.heartbeat = heartbeat
        sessions[identity] = session
        send(.ping(PluginLinkPing()), on: session.connection)
    }

    private func notePong(_ identity: ObjectIdentifier) {
        guard var session = sessions[identity], var heartbeat = session.heartbeat else { return }
        heartbeat.isAwaitingPong = false
        heartbeat.pongGeneration += 1
        heartbeat.pongDeadline?.cancel()
        heartbeat.pongDeadline = nil
        session.heartbeat = heartbeat
        sessions[identity] = session
    }

    /// pong timeout: stops this connection's heartbeat and reports it. The process ending and restarting is not here -- this server
    /// only reports facts, and disposition belongs to process management.
    private func handlePongTimeout(_ identity: ObjectIdentifier, generation: Int) {
        guard var session = sessions[identity], session.isReady, !session.shutdownSent,
              let heartbeat = session.heartbeat, heartbeat.isAwaitingPong,
              heartbeat.pongGeneration == generation, let pluginID = session.pluginID
        else { return }
        heartbeat.pinger.cancel()
        session.heartbeat = nil
        session.heartbeatFailed = true
        sessions[identity] = session
        SlashVibeLog.log(
            "pluginLink.session heartbeat timed out plugin=\(pluginID)",
            category: .devicePlugin,
            level: .warning)
        emitConnection(.heartbeatTimedOut(pluginID: pluginID))
    }

    /// The first stage of stopping: sends `shutdown` to the active connection. Returns once submitted without waiting for the write -- the stop
    /// timer belongs to process management, and hanging here would delay the start of the timer that escalates to a signal.
    @discardableResult
    public func sendShutdown(to pluginID: String) async -> Bool {
        guard let identity = activeByPlugin[pluginID], var session = sessions[identity] else {
            return false
        }
        // Heartbeats are not counted during stopping: a plugin cleaning up in deactivate for more than one heartbeat period is not hung,
        // and the stop timeout is timed separately.
        stopHeartbeat(&session)
        session.shutdownSent = true
        sessions[identity] = session
        send(.shutdown(PluginLinkShutdown()), on: session.connection)
        return true
    }

    public func sendDisplayNotice(_ notice: DevicePluginDisplayNotice, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(Self.wireMessage(for: notice), on: session.connection)
    }

    public func sendDisplayAvailable(to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(.displayAvailable(PluginLinkDisplayAvailable()), on: session.connection)
    }

    /// Broadcast goes only to the currently active connections (the sessions activeByPlugin points to); there is no suspension point in the iteration body,
    /// so there is no reentrancy window where the table is changed mid-iteration.
    public func sendDisplayAvailableToAll() async {
        for identity in activeByPlugin.values {
            guard let session = sessions[identity] else { continue }
            send(.displayAvailable(PluginLinkDisplayAvailable()), on: session.connection)
        }
    }

    public func sendJoystickEvent(_ event: DevicePluginJoystickEvent, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(.joystickState(Self.wirePayload(for: event)), on: session.connection)
    }

    public func sendKeyEvent(_ event: DevicePluginKeyEvent, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(.keyState(PluginLinkKeyState(
            key: Int(event.key.rawValue),
            pressed: event.pressed,
            sequence: Int(event.sequence),
            eventTimeMs: Int(event.eventTimeMilliseconds),
            generation: Int(event.generation))), on: session.connection)
    }

    public func sendMicNotice(_ notice: DeviceMicNotice, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(Self.wireMessage(for: notice), on: session.connection)
    }

    /// Microphone audio downlink (plugin-link-v1 "Audio channel"): returns once submitted without waiting for the write. Each
    /// connection has at most 1 frame in flight + 1 latest candidate, and the candidate is released only after the connection finishes writing -- when the plugin reads slowly, new frames
    /// only replace the candidate, nothing piles up inside the connection, and the submitter is not held up by any single connection.
    public func sendMicAudio(_ pcm: Data, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], sessions[identity] != nil else { return }
        guard let outbound = sessions[identity]?.micAdmission.offer(pcm) else {
            logMicConflation(identity: identity, pluginID: pluginID)
            return
        }
        writeMicAudio(outbound, identity: identity)
    }

    private func writeMicAudio(_ pcm: Data, identity: ObjectIdentifier) {
        guard let connection = sessions[identity]?.connection else { return }
        sendBinary(op: PluginLinkBinaryOp.micAudioFrame, payload: pcm, on: connection) { [weak self] in
            Task { await self?.micAudioWritten(identity: identity) }
        }
    }

    /// The in-flight frame finished writing (or the connection write failed): the candidate becomes in-flight and is sent on. When the connection has already wrapped up, there is nothing to do.
    private func micAudioWritten(identity: ObjectIdentifier) {
        guard let candidate = sessions[identity]?.micAdmission.writeFinished() else { return }
        writeMicAudio(candidate, identity: identity)
    }

    /// Evidence line for candidate replacement: one line is left for every 50 frames accumulated (20 ms frames, i.e. 1 second of audio), so a slowly reading
    /// connection that keeps dropping frames does not flood the log frame by frame.
    private func logMicConflation(identity: ObjectIdentifier, pluginID: String) {
        guard let replaced = sessions[identity]?.micAdmission.replacedCount,
              replaced != 0, replaced.isMultiple(of: Self.micConflationLogInterval) else { return }
        SlashVibeLog.log(
            "pluginLink mic audio conflated plugin=\(pluginID) total=\(replaced)",
            category: .devicePlugin,
            level: .notice)
    }

    public func sendPageMessage(_ data: PluginValue, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(.pageMessage(PluginLinkPageMessage(data: DevicePluginViewParser.json(from: data))), on: session.connection)
    }

    public func sendLanguageChanged(_ language: String, to pluginID: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        send(.languageChanged(PluginLinkLanguageChanged(language: language)), on: session.connection)
    }

    public func closeForProtocolViolation(pluginID: String, message: String) async {
        guard let identity = activeByPlugin[pluginID], let session = sessions[identity] else { return }
        reject(session, code: .invalidMessage, message: message)
    }

    /// The single mapping point from Domain notification → PluginLink wire op (the coordinator only sees Domain shapes).
    private static func wireMessage(for notice: DevicePluginDisplayNotice) -> PluginLinkMessage {
        switch notice {
        case .started(let parameters, let fps):
            return .displayStarted(PluginLinkDisplayStarted(
                width: parameters.width,
                height: parameters.height,
                logicalWidth: parameters.logicalWidth,
                logicalHeight: parameters.logicalHeight,
                format: parameters.format,
                maxFrameBytes: parameters.maxFrameBytes,
                fps: fps))
        case .startDenied(let reason):
            return .displayStartDenied(PluginLinkDisplayStartDenied(reason: reason))
        case .stopped(let reason):
            return .displayStopped(PluginLinkDisplayStopped(reason: reason))
        case .frameRejected(let reason):
            return .displayFrameRejected(PluginLinkDisplayFrameRejected(reason: reason))
        }
    }

    /// The single mapping point from Domain microphone notification → PluginLink wire op, same as above. The reason is taken directly from Domain's
    /// closed set (plugin-link-v1 "Termination reason catalog").
    private static func wireMessage(for notice: DeviceMicNotice) -> PluginLinkMessage {
        switch notice {
        case .subscribed(let format, let origin):
            return .micSubscribed(PluginLinkMicSubscribed(format: format, source: origin))
        case .denied(let reason):
            return .micSubscribeDenied(PluginLinkMicSubscribeDenied(reason: reason))
        case .stopped(let reason):
            return .micStopped(PluginLinkMicStopped(reason: reason))
        }
    }

    /// The single mapping point from Domain input event → wire fact fields (one of two), same as above.
    private static func wirePayload(for event: DevicePluginJoystickEvent) -> PluginLinkJoystickState {
        let direction: DevicePluginJoystickEvent.Direction?
        let reset: Bool?
        switch event.fact {
        case .direction(let value):
            direction = value
            reset = nil
        case .reset:
            direction = nil
            reset = true
        }
        return PluginLinkJoystickState(
            direction: direction,
            reset: reset,
            sequence: Int(event.sequence),
            eventTimeMs: Int(event.eventTimeMilliseconds),
            generation: Int(event.generation))
    }

    private func emitProtocolError(_ pluginID: String, _ detail: String) {
        for continuation in connectionContinuations.values {
            continuation.yield(.protocolError(pluginID: pluginID, detail: detail))
        }
    }

    private func reject(_ session: Session, code: PluginLinkErrorCode, message: String) {
        // A rejection after the handshake (known plugin) must let the author see the reason; a token that is invalid before the handshake has no plugin to attribute it to.
        if let pluginID = session.pluginID {
            emitProtocolError(pluginID, "\(code.rawValue): \(message)")
        }
        SlashVibeLog.log(
            "pluginLink.session rejected code=\(code.rawValue) detail=\(message)",
            category: .devicePlugin,
            level: .warning)
        send(.error(PluginLinkErrorPayload(code: code, message: message)), on: session.connection, thenClose: true)
    }

    private func send(_ message: PluginLinkMessage, on connection: NWConnection, thenClose: Bool = false) {
        guard let data = try? encoder.encode(message) else {
            connection.cancel()
            return
        }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "pluginLink", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard thenClose else { return }
            Task { await self?.closeSession(ObjectIdentifier(connection)) }
        })
    }

    /// A 32-byte random hexadecimal string.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in
            UInt8.random(in: .min ... .max, using: &generator)
        }
        .map { String(format: "%02x", $0) }
        .joined()
    }

    /// Host → plugin binary downlink (plugin-link-v1 "Message catalog"): the first byte is the binary op,
    /// the payload follows as-is with no extra header. `written` is called after this batch of bytes is accepted by the socket buffer; when the buffer
    /// is full (the peer does not read) it stops, and continues only once space is freed.
    private func sendBinary(
        op: UInt8,
        payload: Data,
        on connection: NWConnection,
        written: (@Sendable () -> Void)? = nil
    ) {
        var data = Data([op])
        data.append(payload)
        let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(identifier: "pluginLink", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in
            written?()
        })
    }
}
