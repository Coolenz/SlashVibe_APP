import CryptoKit
import Foundation
import OSLog
import SlashVibeDomain
import SlashVibeDeviceProtocols

public final class CDCTransport: @unchecked Sendable {
    private static let transportLogger = Logger(subsystem: "com.slashvibe.desktop", category: "screenTransport")
    /// Same category as the App-side plugin display surface (SlashVibeLog.devicePlugin):
    /// one dev_log.sh filter sees the whole pixel frame channel across both processes.
    private static let pluginDisplayLogger = Logger(subsystem: "com.slashvibe.desktop", category: "devicePlugin")

    /// The device runtime's own log outlet (IPC session, runtime assembly). It shares the plugin display surface's logger
    /// and category: every piece of "who tore the link down" evidence in the helper lands in the same filter.
    /// The level mapping matches the host `SlashVibeLog`; this module cannot import Infrastructure, so the mapping is duplicated here.
    public nonisolated static func runtimeLog(_ message: String, level: LogLevel) {
        switch level {
        case .debug: pluginDisplayLogger.debug("\(message, privacy: .public)")
        case .info: pluginDisplayLogger.info("\(message, privacy: .public)")
        case .notice: pluginDisplayLogger.notice("\(message, privacy: .public)")
        case .warning: pluginDisplayLogger.warning("\(message, privacy: .public)")
        case .error: pluginDisplayLogger.error("\(message, privacy: .public)")
        }
    }
    typealias SessionBinding = CDCSessionBinding
    typealias ProjectionContext = CDCProjectionContext

    public var inboundEvents: AsyncStream<ScreenInboundObservation> {
        inboundChannel.makeEventsStream()
    }
    /// The device's result for an already-sent snapshot, carrying the generation of the binding it belongs to.
    public var snapshotResults: AsyncStream<DisplaySnapshotResult> {
        snapshotResultBroadcaster.makeStream()
    }
    var connectionStates: AsyncStream<ScreenConnectionState> {
        connectionStateBroadcaster.makeStream()
    }
    public var settingsResponses: AsyncStream<ScreenSettingsResponse> {
        settingsHandler.makeResponsesStream()
    }
    let supportsFragmentation = true
    let supportsBidirectionalEvents = true

    private static let inputReportHistoryLimit = 256
    /// Terminal-state wait of a sound-effect transaction; the IPC sound-effect budget is 20 seconds, and this leaves margin for transport and the reply.
    private static let soundAssetTerminalTimeout: Duration = .seconds(15)

    private struct SoundAssetTransactionKey: Hashable {
        let slot: ScreenSoundSlot
        let requestID: UInt32
    }

    private let inboundChannel = CDCInboundChannel(historyLimit: inputReportHistoryLimit)
    private let snapshotResultBroadcaster = CDCEventFanout<DisplaySnapshotResult>(
        bufferingPolicy: .bufferingOldest(256))
    private let connectionStateBroadcaster = CDCConnectionStateFanout()
    private let projectionHandler = CDCProjectionHandler()
    private let settingsHandler = CDCSettingsHandler()
    private let configuredPath: String?
    private let firmwareInspectionTimeout: Duration
    /// Single handshake wait: the wait after each hello resend, and the wait for the identity echo after binding.
    private let helloAttemptInterval: Duration
    private let discoverPaths: @Sendable () -> [String]
    private let makeConnection: @Sendable (String) -> any CDCConnection
    /// Frame decoder dedicated to the read loop; advanced or reset only inside `stateLock`.
    private var frameDecoder = USBHDLCFrameDecoder()
    private let writer = CDCWriter()
    private let ownershipTransitionLock = CDCAsyncLock()
    private let stateLock = NSLock()
    private var inputDiagnosticsHandler: (@Sendable (ScreenDebugInputDiagnostics, EndpointBindingGeneration) -> Void)?

    /// Control message client for address 2. It follows the serial connection rather than the device business session: the device resets its control message
    /// session only when DTR is pulled low or USB disconnects, so the request number is zeroed only when the serial connection changes (`reset()` in `reconnect`),
    /// and stays unchanged during a maintenance handover and while re-binding the device business session.
    private lazy var controlClient = CDCControlMessageClient(
        write: { [weak self] data in
            guard let self else { throw CDCTransportError.notConnected }
            try await self.writeControlFrame(data)
        },
        configuration: .init(log: { message in
            Self.transportLogger.notice("\(message, privacy: .public)")
        })
    )

    /// Scoped by the composition root to hardware practice; never owns tutorial truth.
    public func setInputDiagnosticsHandler(_ handler: (@Sendable (ScreenDebugInputDiagnostics, EndpointBindingGeneration) -> Void)?) {
        stateLock.withLock { inputDiagnosticsHandler = handler }
    }

    /// Handle that correlates in-flight writes within the device business layer; not sent over the wire.
    private var reportSequence: UInt16 = 1
    private var connection: (any CDCConnection)?
    private var readTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
    private var running = false
    private var lifecycleEpoch: UInt64 = 0
    private var reconnectInProgressEpoch: UInt64?
    private var connectionGeneration: UInt64 = 0
    private var ownershipEpoch: UInt64 = 0
    private var sessionID: UInt64 = 0

    /// Channel of the device's current display surface. Sent once when the display mode is confirmed; sent once more after the handshake: the host voided the channel
    /// when the device was lost, and it relies on this to re-establish it after reconnect.
    private let displayChannelStream = AsyncStream<DisplayChannel>.makeStream()
    public var displayChannelStates: AsyncStream<DisplayChannel> { displayChannelStream.stream }

    /// Key and joystick changes of the device during streaming, handed to the holder of the plugin display session (payload of IPC `pluginInputEvents`).
    private let pluginInputStream = AsyncStream<DevicePluginDisplayInputEvent>.makeStream()
    public var pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent> { pluginInputStream.stream }

    /// The device's current display mode; cleared after a connection generation change and read back at the handshake.
    private var displayMode: USBDisplayMode?
    /// True while the handshake reads back and takes back the display mode: during this time the mode may first read as streaming and then be switched back,
    /// and sending the channel each time would let the host see a plugin channel that does not exist, so only the final value is sent once at the end.
    private var isReestablishingDisplayMode = false
    /// Wait limit of `display.mode.set`: the device's action deadline is 1500 ms, plus queueing and transport.
    private static let displayModeSetTimeout: Duration = .seconds(3)

    /// Read the device's display mode (`display.mode.read` at address 2).
    func readDisplayMode() async throws -> USBDisplayMode {
        let binding = try displayModeBinding(for: USBDisplayModeControl.read)
        let mode: USBDisplayMode
        do {
            mode = try USBDisplayModeControl.mode(from: try await controlClient.request(USBDisplayModeControl.read))
        } catch is CancellationError {
            throw CancellationError()
        } catch is USBDisplayModeError {
            throw DisplayModeTransitionError.malformed
        } catch {
            throw Self.displayModeError(error)
        }
        try confirmDisplayModeBinding(binding)
        recordDisplayMode(mode)
        return mode
    }

    /// Switch the device's display mode (`display.mode.set` at address 2), returning the mode the device confirmed.
    func setDisplayMode(_ target: USBDisplayMode) async throws -> USBDisplayMode {
        let binding = try displayModeBinding(for: USBDisplayModeControl.set)
        let mode: USBDisplayMode
        do {
            mode = try USBDisplayModeControl.mode(from: try await controlClient.request(
                USBDisplayModeControl.set, args: USBDisplayModeControl.args(for: target),
                timeout: Self.displayModeSetTimeout))
        } catch is CancellationError {
            throw CancellationError()
        } catch is USBDisplayModeError {
            throw DisplayModeTransitionError.malformed
        } catch {
            throw Self.displayModeError(error)
        }
        try confirmDisplayModeBinding(binding)
        recordDisplayMode(mode)
        return mode
    }

    /// Preconditions of a display mode request: no maintenance in progress, a current binding exists, and the handshake enumerated this method.
    private func displayModeBinding(for method: USBControlMethod) throws -> SessionBinding {
        try stateLock.withLock { () throws -> SessionBinding in
            guard !firmwareMaintenance.isActive, let binding = currentSessionBindingLocked(),
                  controlMethods.contains(method) else {
                throw DisplayModeTransitionError.unavailable
            }
            return binding
        }
    }

    /// The display mode belongs only to the generation of binding that issued the request.
    private func confirmDisplayModeBinding(_ binding: SessionBinding) throws {
        guard stateLock.withLock({ currentSessionBindingLocked() == binding }) else {
            throw DisplayModeTransitionError.unavailable
        }
    }

    /// Address 2 errors are merged into the kinds that mode settling must distinguish; link-layer errors all count as unavailable.
    private static func displayModeError(_ error: Error) -> DisplayModeTransitionError {
        switch error {
        case let error as CDCControlMessageError:
            switch error {
            case .device(let failure): return .rejected(code: failure.code)
            case .timeout: return .unanswered
            case .malformed: return .malformed
            case .disconnected, .helloRequired: return .unavailable
            }
        default:
            return .unavailable
        }
    }

    /// Record the display mode the device confirmed and notify the host of the changes it brings: send the channel if it changed; if the device's input destination changed
    /// (entering or leaving streaming), invalidate the host's input state.
    private func recordDisplayMode(_ mode: USBDisplayMode) {
        let change = stateLock.withLock { () -> (channel: Bool, inputRedirected: Bool) in
            let previous = displayMode
            displayMode = mode
            // The handshake read-back updates only the facts; notification is left to the single send at the end of the handshake.
            if isReestablishingDisplayMode || previous == mode { return (false, false) }
            return (true, mode == .streaming || previous == .streaming)
        }
        guard change.channel else { return }
        if change.inputRedirected, let binding = stateLock.withLock({ currentSessionBindingLocked() }),
           runtimeGateway.isCurrent(binding) {
            inboundChannel.displayModeChanged(
                enteringStreaming: mode == .streaming, binding: binding,
                pluginInput: { [pluginInputStream] in pluginInputStream.continuation.yield($0) })
        }
        displayChannelStream.continuation.yield(mode.displayChannel)
    }

    /// After the handshake, send the current channel to the host, even if the value is unchanged. Do not send when the display mode was not read: what the device actually shows is unknown,
    /// and the host keeps treating the channel as unknown.
    private func publishDisplayChannel() {
        guard let mode = stateLock.withLock({ displayMode }) else { return }
        displayChannelStream.continuation.yield(mode.displayChannel)
    }

    /// Construct the driver of the plugin display session: the display mode is switched via this transport's address 2 requests, and full-screen images go through vendor bulk.
    public func makePluginDisplayRunner(
        bulkConnectionFactory: @escaping @Sendable () -> any PluginDisplayBulkConnection
    ) -> PluginDisplaySessionRunner {
        PluginDisplaySessionRunner(
            readMode: { [weak self] in
                guard let self else { throw DisplayModeTransitionError.unavailable }
                return try await self.readDisplayMode()
            },
            setMode: { [weak self] target in
                guard let self else { throw DisplayModeTransitionError.unavailable }
                return try await self.setDisplayMode(target)
            },
            bulkConnectionFactory: bulkConnectionFactory,
            log: { message, level in Self.runtimeLog(message, level: level) })
    }
    private var sessionReady = false
    private var recoveryModeReady = false
    private var lastDeviceInfo: ScreenDeviceInfo?
    /// Methods enumerated by `sys.protocol.list` in the handshake.
    private var controlMethods: Set<USBControlMethod> = []
    /// The binding awaiting the identity echo; only a `0x02` echoing the same session ID is accepted.
    private var bindWaiter: (sessionID: UInt64, response: CDCTimedResponse<Result<USBDeviceSessionIdentity, CDCTransportError>>)?
    /// In-flight sound-effect transaction; the device identifies one by slot and request ID, and `0x38` is matched on those two values on arrival.
    private var soundAssetWaiters: [
        SoundAssetTransactionKey:
            CDCTimedResponse<Result<USBSoundAssetResult, CDCTransportError>>
    ] = [:]
    private let inspectionHandler = CDCInspectionHandler()
    private let boardLEDHandler = CDCLEDHandler()
    /// Light maintenance queries (TXUSB presence, address 5 status): complete under the runtime write permit and create no maintenance reservation.
    private let txUSBStatusHandler = CDCTXUSBStatusHandler()
    private let lightStatusHandler = CDCLightMaintenanceStatusHandler()
    private var lightMaintenanceSequence: UInt16 = 0
    private var reconnectBackoffIndex = 0
    private var currentPath: String?
    private var validatedPath: String?
    private var discoveryCandidateIndex = 0
    private var firmwareMaintenance = CDCFirmwareMaintenanceState()
    private var maintenancePublicationFailures = 0

    var maintenancePublicationFailureCount: Int {
        stateLock.withLock { maintenancePublicationFailures }
    }
    private var testPauseHandler: (@Sendable (CDCTransportPausePoint) async -> Void)?
    private lazy var runtimeGateway = CDCRuntimeGateway(
        writer: writer,
        acquire: { [weak self] in
            guard let self else { throw CDCTransportError.notConnected }
            return try self.acquireRuntimeAuthority()
        },
        validate: { [weak self] authority in
            guard let self else { return false }
            return self.stateLock.withLock {
                self.runtimeAuthorityMatchesLocked(authority)
            }
        },
        validateBinding: { [weak self] binding in
            guard let self else { return false }
            return self.stateLock.withLock {
                self.bindingMatchesLocked(binding)
            }
        },
        reconnect: { [weak self] connection, permit, reason in
            await self?.handleConnectionFailure(
                connection,
                reason: reason,
                expectedPermit: permit
            )
        }
    )

    public init(
        serialPath: String? = nil,
        firmwareInspectionTimeout: Duration = .seconds(2),
        helloAttemptInterval: Duration = .milliseconds(500),
        discoverPaths: @escaping @Sendable () -> [String] = { CDCPortDiscovery.discoverCandidatePaths() },
        makeConnection: @escaping @Sendable (String) -> any CDCConnection = { POSIXCDCConnection(path: $0) }
    ) {
        configuredPath = serialPath
        self.firmwareInspectionTimeout = firmwareInspectionTimeout
        self.helloAttemptInterval = helloAttemptInterval
        self.discoverPaths = discoverPaths
        self.makeConnection = makeConnection
    }

    func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession {
        await ownershipTransitionLock.acquire(priority: .control)
        do {
            let session = try await acquireFirmwareUpdateSessionWhileTransitionLocked()
            await ownershipTransitionLock.release()
            return session
        } catch {
            await ownershipTransitionLock.release()
            throw error
        }
    }

    private func acquireFirmwareUpdateSessionWhileTransitionLocked() async throws -> any FirmwareMaintenanceSession {
        let reservationID = UUID()
        let prepared = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            source: ObjectIdentifier,
            previousGeneration: UInt64,
            generation: UInt64,
            lifecycleEpoch: UInt64,
            previousOwnershipEpoch: UInt64,
            ownershipEpoch: UInt64,
            path: String
        ) in
            guard running else {
                throw CDCTransportError.notConnected
            }
            guard !firmwareMaintenance.isActive else {
                throw CDCTransportError.maintenanceSessionBusy
            }
            guard let connection, let currentPath else {
                throw CDCTransportError.notConnected
            }
            return (
                connection,
                ObjectIdentifier(connection),
                connectionGeneration,
                connectionGeneration &+ 1,
                lifecycleEpoch,
                ownershipEpoch,
                ownershipEpoch &+ 1,
                currentPath
            )
        }
        let reservation = CDCFirmwareMaintenanceReservation(
            id: reservationID,
            lifecycleEpoch: prepared.lifecycleEpoch,
            ownershipEpoch: prepared.ownershipEpoch,
            expectedPath: prepared.path
        )

        let activated = await writer.activateMaintenance(
            reservationID: reservationID,
            lifecycleEpoch: prepared.lifecycleEpoch,
            ownershipEpoch: prepared.ownershipEpoch,
            source: prepared.source,
            generation: prepared.generation
        )
        precondition(activated, "CDC writer ownership regressed while acquiring maintenance.")
        let invalidation = stateLock.withLock { () -> SessionInvalidation? in
            guard running,
                  lifecycleEpoch == prepared.lifecycleEpoch,
                  ownershipEpoch == prepared.previousOwnershipEpoch,
                  connectionGeneration == prepared.previousGeneration,
                  connection === prepared.connection,
                  !firmwareMaintenance.isActive else { return nil }
            ownershipEpoch = prepared.ownershipEpoch
            connectionGeneration = prepared.generation
            let invalidation = clearSessionLocked(preservingCurrentPath: true)
            precondition(firmwareMaintenance.activate(reservation))
            return invalidation
        }
        precondition(invalidation != nil, "CDC ownership changed while acquiring maintenance.")
        finishSessionInvalidation(invalidation!)

        discoveryTask?.cancel()
        handshakeTask?.cancel()
        discoveryTask = nil
        handshakeTask = nil
        if let transferable = prepared.connection as? any CDCConnectionOwnershipTransfer,
           let lease = transferable.detachOwnershipLease() {
            stateLock.withLock { firmwareMaintenance.attachOwnershipLease(lease) }
        }
        connectionStateBroadcaster.publish(ScreenConnectionState(
            phase: .degraded,
            bindingGeneration: EndpointBindingGeneration(rawValue: prepared.generation),
            reason: "Screen firmware maintenance session is active."
        ))
        guard await publishMaintenanceEvent(
            .connected(path: prepared.path),
            reservation: reservation,
            ownershipTransitionHeld: true
        ) else {
            throw CDCTransportError.maintenanceSessionReleased
        }

        return CDCFirmwareMaintenanceSession(
            events: reservation.events,
            sendRequest: { [weak self] request in
                guard let self else { throw CDCTransportError.notConnected }
                try await self.sendMaintenanceRequest(request, reservationID: reservationID)
            },
            sendDebugCommand: { [weak self] command in
                guard let self else { throw CDCTransportError.notConnected }
                try await self.sendMaintenanceDebugCommand(command, reservationID: reservationID)
            },
            release: { [weak self] in
                await self?.releaseFirmwareUpdateSession(reservationID: reservationID)
            }
        )
    }

    private func sendMaintenanceRequest(
        _ request: USBMaintenanceRequest,
        reservationID: UUID
    ) async throws {
        try await writeFirmwareUpdateFrame(
            USBHDLCFrame(address: .maintenance, body: request.encoded()), reservationID: reservationID)
    }

    /// The device drops debug frames containing CR, LF, or NUL, so such a command sent out would only wait for the timeout.
    private func sendMaintenanceDebugCommand(
        _ command: String,
        reservationID: UUID
    ) async throws {
        guard !command.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D || $0 == 0x00 }) else {
            throw CDCTransportError.invalidControlPayload
        }
        try await writeFirmwareUpdateFrame(
            USBHDLCFrame(address: .debug, body: Data(command.utf8)), reservationID: reservationID)
    }

    private func writeFirmwareUpdateFrame(
        _ frame: USBHDLCFrame,
        reservationID: UUID
    ) async throws {
        let state = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            permit: CDCWritePermit
        ) in
            guard let reservation = firmwareMaintenance.reservation(matching: reservationID) else {
                throw CDCTransportError.maintenanceSessionReleased
            }
            guard !reservation.isTerminal else {
                throw CDCTransportError.maintenanceSessionReleased
            }
            guard let connection else { throw CDCTransportError.notConnected }
            return (
                connection,
                CDCWritePermit(
                    owner: .maintenance(reservationID),
                    lifecycleEpoch: reservation.lifecycleEpoch,
                    ownershipEpoch: reservation.ownershipEpoch,
                    source: ObjectIdentifier(connection),
                    generation: connectionGeneration
                )
            )
        }
        do {
            try await writer.write(
                USBHDLCFrameCodec.encode(frame), to: state.connection, permit: state.permit,
                priority: .control)
        } catch {
            if !Self.isFencedWriteError(error) {
                Task { [weak self] in
                    await self?.handleConnectionFailure(
                        state.connection,
                        reason: error.localizedDescription,
                        expectedPermit: state.permit
                    )
                }
            }
            throw error
        }
    }

    private func releaseFirmwareUpdateSession(reservationID: UUID) async {
        await ownershipTransitionLock.acquire(priority: .control)
        let prepared = stateLock.withLock { () -> (
            reservation: CDCFirmwareMaintenanceReservation,
            connection: (any CDCConnection)?,
            previousGeneration: UInt64,
            generation: UInt64,
            sessionID: UInt64,
            lifecycleEpoch: UInt64,
            previousOwnershipEpoch: UInt64,
            ownershipEpoch: UInt64,
            ownershipLease: POSIXCDCPortOwnershipLease?
        )? in
            guard running,
                  let reservation = firmwareMaintenance.reservation(matching: reservationID) else { return nil }
            return (
                reservation,
                connection,
                connectionGeneration,
                connectionGeneration &+ 1,
                Self.makeSessionID(),
                lifecycleEpoch,
                ownershipEpoch,
                ownershipEpoch &+ 1,
                firmwareMaintenance.ownershipLease
            )
        }
        guard let prepared else {
            await ownershipTransitionLock.release()
            return
        }

        let activated: Bool
        if let connection = prepared.connection {
            activated = await writer.activateRuntime(
                lifecycleEpoch: prepared.lifecycleEpoch,
                ownershipEpoch: prepared.ownershipEpoch,
                source: ObjectIdentifier(connection),
                generation: prepared.generation
            )
        } else {
            activated = await writer.invalidate(
                lifecycleEpoch: prepared.lifecycleEpoch,
                ownershipEpoch: prepared.ownershipEpoch,
                generation: prepared.generation
            )
        }
        precondition(activated, "CDC writer ownership regressed while releasing maintenance.")

        let invalidation = stateLock.withLock { () -> SessionInvalidation? in
            guard running,
                  lifecycleEpoch == prepared.lifecycleEpoch,
                  ownershipEpoch == prepared.previousOwnershipEpoch,
                  connectionGeneration == prepared.previousGeneration,
                  firmwareMaintenance.matches(reservationID: reservationID),
                  connection === prepared.connection else { return nil }
            precondition(firmwareMaintenance.remove(reservationID: reservationID) != nil)
            ownershipEpoch = prepared.ownershipEpoch
            connectionGeneration = prepared.generation
            let invalidation = clearSessionLocked(preservingCurrentPath: true)
            reportSequence = 1
            sessionID = prepared.sessionID
            return invalidation
        }
        precondition(invalidation != nil, "CDC ownership changed while releasing maintenance.")
        finishSessionInvalidation(invalidation!)

        prepared.reservation.finish()
        if let connection = prepared.connection {
            if let lease = prepared.ownershipLease,
               let transferable = connection as? any CDCConnectionOwnershipTransfer {
                do {
                    try transferable.assumeOwnership(of: lease)
                } catch {
                    lease.release()
                    await ownershipTransitionLock.release()
                    await handleConnectionFailure(connection, reason: error.localizedDescription)
                    return
                }
            } else {
                prepared.ownershipLease?.release()
            }
            startDiscoveryLoop()
            connectionStateBroadcaster.publish(ScreenConnectionState(
                phase: .connecting,
                bindingGeneration: EndpointBindingGeneration(rawValue: prepared.generation),
                reason: currentPath
            ))
            startHandshake(
                connection: connection,
                generation: prepared.generation,
                sessionID: prepared.sessionID
            )
        } else {
            prepared.ownershipLease?.release()
            startDiscoveryLoop()
            Task { [weak self] in
                await self?.reconnect(
                    reason: "Screen firmware maintenance session released while disconnected.",
                    lifecycleEpoch: prepared.lifecycleEpoch
                )
            }
        }
        await ownershipTransitionLock.release()
    }

    func installTestPauseHandler(_ handler: @escaping @Sendable (CDCTransportPausePoint) async -> Void) {
        stateLock.withLock { testPauseHandler = handler }
    }

    /// Test-only pause point: the handler is assembled only by tests and is always nil in production.
    private func testPause(_ point: CDCTransportPausePoint) async {
        guard let handler = stateLock.withLock({ testPauseHandler }) else { return }
        await handler(point)
    }

    private static func zeroArgPause(
        _ handler: (@Sendable (CDCTransportPausePoint) async -> Void)?,
        at point: CDCTransportPausePoint
    ) -> (@Sendable () async -> Void)? {
        guard let handler else { return nil }
        return { await handler(point) }
    }

    var hasCurrentProjectionBinding: Bool {
        stateLock.withLock { currentSessionBindingLocked() != nil }
    }

    func currentProjectionContext(
        expectedGeneration: EndpointBindingGeneration
    ) -> ProjectionContext? {
        stateLock.withLock {
            guard let binding = currentSessionBindingLocked(),
                  binding.generation == expectedGeneration.rawValue,
                  let lastDeviceInfo else { return nil }
            return ProjectionContext(binding: binding, deviceInfo: lastDeviceInfo)
        }
    }

    func matchesProjectionBinding(_ binding: SessionBinding) -> Bool {
        stateLock.withLock { bindingMatchesLocked(binding) }
    }

    /// Write the fragments of a snapshot to the link. Returns once written, and the commit result arrives via `snapshotResults`.
    func publishProjection(
        _ frames: [ScreenPacketFrame],
        context: ProjectionContext
    ) async -> DisplayProjectionReceipt {
        let pauseHandler = stateLock.withLock { testPauseHandler }
        return await projectionHandler.publish(
            frames,
            context: context,
            gateway: runtimeGateway,
            beforeTransmission: Self.zeroArgPause(pauseHandler, at: .beforeProjectionTransmission)
        )
    }

    func start() async {
        guard let epoch = stateLock.withLock({ () -> UInt64? in
            guard !running else { return nil }
            lifecycleEpoch &+= 1
            running = true
            return lifecycleEpoch
        }) else { return }
        connectionStateBroadcaster.publish(ScreenConnectionState(phase: .discovering))
        CDCLinkDiagnostics.shared.startWatchdog()
        startDiscoveryLoop()
        await reconnect(reason: "Initial CDC display connection.", lifecycleEpoch: epoch)
    }

    func stop() async {
        CDCLinkDiagnostics.shared.stopWatchdog()
        await ownershipTransitionLock.acquire(priority: .control)
        let stopped = stateLock.withLock { () -> (
            connection: (any CDCConnection)?,
            generation: UInt64?,
            lifecycleEpoch: UInt64,
            ownershipEpoch: UInt64,
            reservation: CDCFirmwareMaintenanceReservation?,
            ownershipLease: POSIXCDCPortOwnershipLease?,
            invalidation: SessionInvalidation
        ) in
            running = false
            lifecycleEpoch &+= 1
            ownershipEpoch &+= 1
            let current = connection
            let generation = current == nil ? nil : connectionGeneration
            let invalidation = clearSessionLocked()
            connection = nil
            let maintenance = firmwareMaintenance.reset()
            return (
                current,
                generation,
                lifecycleEpoch,
                ownershipEpoch,
                maintenance.reservation,
                maintenance.ownershipLease,
                invalidation
            )
        }
        finishSessionInvalidation(stopped.invalidation)
        readTask?.cancel()
        discoveryTask?.cancel()
        handshakeTask?.cancel()
        readTask = nil
        discoveryTask = nil
        handshakeTask = nil
        controlClient.reset()
        stateLock.withLock { frameDecoder.reset() }
        _ = await writer.invalidate(
            lifecycleEpoch: stopped.lifecycleEpoch,
            ownershipEpoch: stopped.ownershipEpoch,
            generation: connectionGeneration
        )
        await stopped.connection?.close()
        stopped.ownershipLease?.release()
        if let reservation = stopped.reservation {
            _ = await publishMaintenanceEvent(
                .disconnected(reason: "CDC transport stopped."),
                reservation: reservation,
                ownershipTransitionHeld: true
            )
        }
        stopped.reservation?.finish()
        connectionStateBroadcaster.publish(ScreenConnectionState(
            phase: .disconnected,
            bindingGeneration: stopped.generation.map(EndpointBindingGeneration.init(rawValue:))
        ))
        await ownershipTransitionLock.release()
    }

    func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws {
        try ensureRuntimeAvailable()
        try await settingsHandler.send(command, using: controlClient)
    }

    /// Host screen state is sent down via the device business body at address 1; the device does not send a confirmation after accepting it.
    public func sendHostDisplayState(
        _ state: HostDisplayPowerState,
        expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try Task.checkCancellation()
        let lease = try runtimeGateway.acquireLease()
        guard lease.generation == expectedGeneration.rawValue else {
            throw CDCTransportError.staleWrite
        }
        let payload = USBHostDisplayStatePayload(state: state == .asleep ? .asleep : .awake)
        do {
            try await runtimeGateway.writeDeviceBusiness(
                .hostDisplayState, payload: payload.encoded(), using: lease
            )
        } catch {
            if !Self.isFencedWriteError(error) {
                await runtimeGateway.requestReconnect(for: lease, reason: error.localizedDescription)
            }
            throw error
        }
    }

    /// The result of a user action is returned to the device via the device business body at address 1; the device does not send a confirmation.
    public func sendUserActionResult(
        _ result: USBUserActionResult,
        expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try await writeDeviceBusinessFenced(
            .userActionResult, payload: result.encoded(), expectedGeneration: expectedGeneration)
    }

    /// The Other dictation result is returned to the device via address 1; the device accepts only a confirmed terminal state that still matches the target.
    public func sendOtherDictationResult(
        _ result: USBOtherDictationResult,
        expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try await writeDeviceBusinessFenced(
            .otherDictationResult, payload: result.encoded(), expectedGeneration: expectedGeneration)
    }

    /// The start and stop of dictation capture are notified to the device via address 1; the device plays a prompt tone accordingly and does not send a confirmation.
    public func sendRecordingState(
        _ state: USBRecordingState,
        expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try await writeDeviceBusinessFenced(
            .recordingState, payload: state.encoded(), expectedGeneration: expectedGeneration)
    }

    /// Device business results belong only to the connection generation that received the corresponding action; writing is rejected after a generation change.
    private func writeDeviceBusinessFenced(
        _ type: USBDeviceBusinessType,
        payload: Data,
        expectedGeneration: EndpointBindingGeneration
    ) async throws {
        try Task.checkCancellation()
        let lease = try runtimeGateway.acquireLease()
        guard lease.generation == expectedGeneration.rawValue else {
            throw CDCTransportError.staleWrite
        }
        do {
            try await runtimeGateway.writeDeviceBusiness(type, payload: payload, using: lease)
        } catch {
            if !Self.isFencedWriteError(error) {
                await runtimeGateway.requestReconnect(for: lease, reason: error.localizedDescription)
            }
            throw error
        }
    }

    func uploadSoundAsset(
        slot: ScreenSoundSlot,
        pcm: Data,
        requestID: UInt32
    ) async throws {
        guard requestID != 0,
              !pcm.isEmpty,
              pcm.count.isMultiple(
                  of: ScreenSoundAssetFormat.bytesPerSample
              ),
              pcm.count <= slot.maximumPCMByteCount,
              pcm.count <= Int(UInt32.max) else {
            throw CDCTransportError.invalidControlPayload
        }
        try ensureRuntimeAvailable()
        let digest = Data(SHA256.hash(data: pcm))
        let key = SoundAssetTransactionKey(slot: slot, requestID: requestID)
        let waiter = registerSoundAssetWaiter(key)
        defer { removeSoundAssetWaiter(key) }
        let lease = try runtimeGateway.acquireLease()

        try await writeSoundAsset(
            .soundAssetBegin,
            payload: USBSoundAssetTransaction.beginPayload(
                slot: slot,
                requestID: requestID,
                length: UInt32(pcm.count),
                sha256: digest
            ),
            using: lease
        )
        if try resolveSoundAssetIfReady(waiter) { return }

        var offset = 0
        while offset < pcm.count {
            let end = min(offset + USBSoundAssetTransaction.maximumDataByteCount, pcm.count)
            try await writeSoundAsset(
                .soundAssetData,
                payload: USBSoundAssetTransaction.dataPayload(
                    slot: slot,
                    requestID: requestID,
                    offset: UInt32(offset),
                    bytes: pcm.subdata(in: offset..<end)
                ),
                using: lease
            )
            offset = end
            // A failure returns only one terminal state: stop writing the remaining fragments once an error is seen first.
            if try resolveSoundAssetIfReady(waiter) { return }
        }
        try await writeSoundAsset(
            .soundAssetEnd,
            payload: USBSoundAssetTransaction.commandPayload(slot: slot, requestID: requestID),
            using: lease
        )
        try await awaitSoundAssetTerminal(waiter)
    }

    func clearSoundAsset(
        slot: ScreenSoundSlot,
        requestID: UInt32
    ) async throws {
        guard requestID != 0 else {
            throw CDCTransportError.invalidControlPayload
        }
        try ensureRuntimeAvailable()
        let key = SoundAssetTransactionKey(slot: slot, requestID: requestID)
        let waiter = registerSoundAssetWaiter(key)
        defer { removeSoundAssetWaiter(key) }
        let lease = try runtimeGateway.acquireLease()
        try await writeSoundAsset(
            .soundAssetClear,
            payload: USBSoundAssetTransaction.commandPayload(slot: slot, requestID: requestID),
            using: lease
        )
        try await awaitSoundAssetTerminal(waiter)
    }

    private func writeSoundAsset(
        _ type: USBDeviceBusinessType,
        payload: Data,
        using lease: CDCRuntimeLease
    ) async throws {
        do {
            try await runtimeGateway.writeDeviceBusiness(type, payload: payload, using: lease)
        } catch {
            if !Self.isFencedWriteError(error) {
                await runtimeGateway.requestReconnect(for: lease, reason: error.localizedDescription)
            }
            throw error
        }
    }

    private func registerSoundAssetWaiter(
        _ key: SoundAssetTransactionKey
    ) -> CDCTimedResponse<Result<USBSoundAssetResult, CDCTransportError>> {
        stateLock.withLock {
            precondition(
                soundAssetWaiters[key] == nil,
                "A sound asset transaction may have only one waiter.")
            let waiter = CDCTimedResponse<Result<USBSoundAssetResult, CDCTransportError>>()
            soundAssetWaiters[key] = waiter
            return waiter
        }
    }

    private func removeSoundAssetWaiter(_ key: SoundAssetTransactionKey) {
        stateLock.withLock { _ = soundAssetWaiters.removeValue(forKey: key) }
    }

    /// The terminal state that has already arrived. Returns true on success and throws the device error code on failure.
    private func resolveSoundAssetIfReady(
        _ waiter: CDCTimedResponse<Result<USBSoundAssetResult, CDCTransportError>>
    ) throws -> Bool {
        guard let completion = waiter.recordedValue() else { return false }
        try Self.finishSoundAsset(completion)
        return true
    }

    private func awaitSoundAssetTerminal(
        _ waiter: CDCTimedResponse<Result<USBSoundAssetResult, CDCTransportError>>
    ) async throws {
        guard let completion = await waiter.wait(timeout: Self.soundAssetTerminalTimeout) else {
            throw CDCTransportError.reliableTimeout
        }
        try Self.finishSoundAsset(completion)
    }

    private static func finishSoundAsset(
        _ completion: Result<USBSoundAssetResult, CDCTransportError>
    ) throws {
        let result = try completion.get()
        guard result.errorCode == 0 else {
            throw CDCTransportError.soundAssetFailed(result.errorCode)
        }
    }

    /// Read the accepted controller input counts and direction, without display content.
    public func requestInputDiagnostics() async throws {
        try await sendDebugCommand("SVDBG:UI INPUT")
    }

    public func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        guard let command = CDCDebugTextMapper.debugCommand(for: input) else {
            throw CDCTransportError.unsupportedCapability
        }
        try await sendDebugCommand("SVDBG:\(command)")
    }

    /// Address 4 carries one UTF-8 debug command, with no newline added inside the frame.
    private func sendDebugCommand(_ command: String) async throws {
        let registered = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            permit: CDCWritePermit
        ) in
            guard !firmwareMaintenance.isActive else {
                throw CDCTransportError.runtimeSuspended
            }
            guard let connection, currentSessionBindingLocked() != nil else {
                throw CDCTransportError.notConnected
            }
            return (connection, try runtimeWritePermitLocked(for: connection))
        }
        await testPause(.beforeRuntimeWrite)
        try await writeFrame(
            USBHDLCFrame(address: .debug, body: Data(command.utf8)),
            to: registered.connection, permit: registered.permit)
    }

    /// Write one frame. Write errors that are not fence failures are handed to the connection owner.
    private func writeFrame(
        _ frame: USBHDLCFrame,
        to connection: any CDCConnection,
        permit: CDCWritePermit
    ) async throws {
        do {
            try await writer.write(
                USBHDLCFrameCodec.encode(frame), to: connection, permit: permit, priority: .control)
        } catch {
            if !Self.isFencedWriteError(error) {
                await handleConnectionFailure(
                    connection, reason: error.localizedDescription, expectedPermit: permit)
            }
            throw error
        }
    }

    func requestBoardLED(enabled: Bool?) async throws -> ScreenLEDObservation {
        let prepared = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            binding: SessionBinding,
            permit: CDCWritePermit
        ) in
            guard !firmwareMaintenance.isActive else { throw ScreenLEDError.busy }
            guard let connection, let binding = currentSessionBindingLocked() else {
                throw ScreenLEDError.disconnected
            }
            return (connection, binding, try runtimeWritePermitLocked(for: connection))
        }
        let request = try boardLEDHandler.begin(binding: prepared.binding, enabled: enabled)
        defer { boardLEDHandler.finish(request) }
        guard stateLock.withLock({
            bindingMatchesLocked(prepared.binding)
                && permitMatchesCurrentOwnershipLocked(prepared.permit)
        }) else { throw ScreenLEDError.disconnected }

        let observation = try await withThrowingTaskGroup(of: ScreenLEDObservation.self) { group in
            group.addTask {
                try await self.writeFrame(
                    USBHDLCFrame(address: .debug, body: Data(request.command.utf8)),
                    to: prepared.connection, permit: prepared.permit)
                return try await request.response.wait()
            }
            group.addTask {
                try await Task.sleep(for: self.firmwareInspectionTimeout)
                throw ScreenLEDError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        try Task.checkCancellation()
        guard stateLock.withLock({
            bindingMatchesLocked(prepared.binding)
                && permitMatchesCurrentOwnershipLocked(prepared.permit)
        }) else { throw ScreenLEDError.disconnected }
        return observation
    }

    /// The device's OTA health state, from a single `maint.ota.inspect` at address 2.
    public func queryRunningFirmwareHealth() async throws -> ScreenFirmwareHealthSnapshot {
        let binding = try stateLock.withLock { () throws -> SessionBinding in
            guard !firmwareMaintenance.isActive else {
                throw ScreenFirmwareDeviceInspectionError.maintenanceActive
            }
            guard let binding = controllableFirmwareBindingLocked() else {
                throw ScreenFirmwareDeviceInspectionError.deviceNotReady
            }
            return binding
        }
        let inspection = try await requestOTAInspection()
        guard stateLock.withLock({ currentFirmwareBindingLocked() == binding }) else {
            throw ScreenFirmwareDeviceInspectionError.bindingChanged
        }
        return ScreenFirmwareHealthSnapshot(
            bindingGeneration: EndpointBindingGeneration(rawValue: binding.generation),
            state: inspection.health,
            pendingVerify: inspection.pendingVerify,
            runningPartition: inspection.runningPartition,
            configuredPartition: inspection.configuredPartition,
            recoveryDetected: inspection.recovered
        )
    }

    /// TX battery level comes from a single `TX/status.battery.read` at address 2; the reading belongs only to the generation of binding that issued the read.
    func readTXBattery() async throws -> TXBatteryObservation {
        let binding = try stateLock.withLock { () throws -> SessionBinding in
            guard !firmwareMaintenance.isActive else {
                throw ScreenDebugCommandError.runtimeSuspended
            }
            guard let binding = currentSessionBindingLocked() else {
                throw ScreenDebugCommandError.unavailable
            }
            // Only TX-compatible builds register this method; if the handshake enumeration does not find it, no request is sent.
            guard controlMethods.contains(USBTXBatteryControl.read) else {
                throw ScreenDebugCommandError.unsupportedCapability
            }
            return binding
        }
        let battery: USBTXBattery
        do {
            battery = try USBTXBattery(fields: try await controlClient.request(USBTXBatteryControl.read))
        } catch is CancellationError {
            throw CancellationError()
        } catch is USBTXBatteryError {
            throw ScreenDebugCommandError.failed(
                "TX/status.battery.read returned fields outside the battery contract.")
        } catch {
            throw Self.batteryReadError(error)
        }
        guard stateLock.withLock({ currentSessionBindingLocked() == binding }) else {
            throw ScreenDebugCommandError.unavailable
        }
        return TXBatteryObservation(
            battery: battery,
            bindingGeneration: EndpointBindingGeneration(rawValue: binding.generation))
    }

    /// Battery reading ends with the debug port's unified error surface; the host does not depend on the error types of the transport layer or control messages.
    private static func batteryReadError(_ error: Error) -> ScreenDebugCommandError {
        switch error {
        case let error as CDCControlMessageError:
            switch error {
            case .device(let failure):
                return .failed("\(failure.method) was rejected with \(failure.code).")
            case .timeout(let method):
                return .failed("\(method) was not answered.")
            case .disconnected, .helloRequired:
                return .unavailable
            case .malformed(let method):
                return .failed("\(method) returned a reply that is not a control message.")
            }
        case CDCTransportError.runtimeSuspended, CDCTransportError.maintenanceSessionBusy:
            return .runtimeSuspended
        case CDCTransportError.notConnected, CDCTransportError.maintenanceSessionReleased,
             CDCTransportError.staleWrite:
            return .unavailable
        default:
            return .failed(error.localizedDescription)
        }
    }

    /// A single `diag.firmware.read` at address 2; the reply is matched by the control session request number. hello is handled by the same
    /// connection's handshake task and is not resent on an already-established connection; normal app and Recovery register the same
    /// method. Aligned with the Mac-side USB integration guide in the Screen repo's 11.23 refactor docs, "Address 2: link setup,
    /// version, battery, and settings".
    public func queryRunningFirmwareVersion() async throws -> String {
        try stateLock.withLock { () throws -> Void in
            guard !firmwareMaintenance.isActive else {
                throw ScreenFirmwareDeviceInspectionError.maintenanceActive
            }
            guard controllableFirmwareBindingLocked() != nil else {
                throw ScreenFirmwareDeviceInspectionError.deviceNotReady
            }
        }
        let identity = try await requestFirmwareControl(.firmwareRead, decode: USBFirmwareIdentity.init(fields:))
        guard !identity.version.isEmpty else {
            throw ScreenFirmwareDeviceInspectionError.writeFailed("The device reported an empty firmware version")
        }
        return identity.version
    }

    /// TXUSB presence query: one line of text at address 4, completed under the runtime write permit. It creates no maintenance reservation,
    /// does not tear down the address 1 session, and is mutually exclusive with the install-time maintenance session (the runtime permit cannot be obtained while maintenance is active).
    func queryControllerUSBStatus(timeout: Duration = .seconds(3)) async throws -> ControllerUSBObservation {
        let prepared = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            binding: SessionBinding,
            permit: CDCWritePermit
        ) in
            guard !firmwareMaintenance.isActive else { throw CDCTransportError.runtimeSuspended }
            guard let connection, let binding = controllableFirmwareBindingLocked() else {
                throw CDCTransportError.notConnected
            }
            return (connection, binding, try runtimeWritePermitLocked(for: connection))
        }
        let response = try txUSBStatusHandler.begin()
        defer { txUSBStatusHandler.finish(response) }
        guard stateLock.withLock({
            currentFirmwareBindingLocked() == prepared.binding
                && permitMatchesCurrentOwnershipLocked(prepared.permit)
        }) else { throw CDCTransportError.notConnected }

        return try await withThrowingTaskGroup(of: ControllerUSBObservation.self) { group in
            group.addTask {
                try await self.writeFrame(
                    USBHDLCFrame(address: .debug, body: Data(CDCDebugTextMapper.txUSBStatusCommand.utf8)),
                    to: prepared.connection, permit: prepared.permit)
                return try await response.wait()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw ControllerUSBCheckError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// A single address 5 status query (TX `0x24` / RX `0x54`). The reply is matched on both
    /// operation + sequence; it creates no maintenance reservation and does not tear down the address 1 session, and is rejected when the install-time maintenance session is active.
    func queryMicFirmwareStatus(
        target: DeviceFirmwareTarget, timeout: Duration = .seconds(9)
    ) async throws -> MicFirmwareObservation {
        let operation: USBMaintenanceOperation = target == .tx ? .controllerStatus : .receiverStatus
        let prepared = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            binding: SessionBinding,
            permit: CDCWritePermit,
            request: USBMaintenanceRequest
        ) in
            guard !firmwareMaintenance.isActive else { throw CDCTransportError.runtimeSuspended }
            guard let connection, let binding = controllableFirmwareBindingLocked() else {
                throw CDCTransportError.notConnected
            }
            lightMaintenanceSequence = lightMaintenanceSequence == .max ? 1 : lightMaintenanceSequence + 1
            let request = try USBMaintenanceRequest(
                operation: operation, sequence: lightMaintenanceSequence, argument: 0, payload: Data())
            return (connection, binding, try runtimeWritePermitLocked(for: connection), request)
        }
        let response = try lightStatusHandler.begin(request: prepared.request)
        defer { lightStatusHandler.finish(prepared.request) }
        guard stateLock.withLock({
            currentFirmwareBindingLocked() == prepared.binding
                && permitMatchesCurrentOwnershipLocked(prepared.permit)
        }) else { throw MicFirmwareTransportError.disconnected("Screen binding changed during the status query") }

        return try await withThrowingTaskGroup(of: MicFirmwareObservation.self) { group in
            group.addTask {
                try await self.writeFrame(
                    USBHDLCFrame(address: .maintenance, body: prepared.request.encoded()),
                    to: prepared.connection, permit: prepared.permit)
                return try await response.wait()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MicFirmwareTransportError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        try await inspectDevice(includeDiagnostics: false).device
    }

    func inspectScreenDebug() async throws -> ScreenDebugInspection {
        try await inspectDevice(includeDiagnostics: true)
    }

    /// App name, version, partition, and health come from `maint.ota.inspect` at address 2, and the ELF digest from `diag.firmware.read`;
    /// resource evidence and diagnostic fields come from the text batch at address 4. A standalone Recovery registers only control messages and sends no text.
    private func inspectDevice(includeDiagnostics: Bool) async throws -> ScreenDebugInspection {
        let prepared = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            binding: SessionBinding,
            permit: CDCWritePermit,
            expectsTextEvidence: Bool
        ) in
            guard !firmwareMaintenance.isActive else {
                throw ScreenFirmwareDeviceInspectionError.maintenanceActive
            }
            guard let connection, let binding = controllableFirmwareBindingLocked() else {
                throw ScreenFirmwareDeviceInspectionError.deviceNotReady
            }
            let permit = try runtimeWritePermitLocked(for: connection)
            // Only the normal app replies with text at address 4.
            return (connection, binding, permit, sessionReady)
        }
        let registration = try inspectionHandler.beginInspection(
            binding: prepared.binding, expectsTextEvidence: prepared.expectsTextEvidence)
        defer { inspectionHandler.finishInspection(registration.box) }
        guard stateLock.withLock({
            currentFirmwareBindingLocked() == prepared.binding
                && permitMatchesCurrentOwnershipLocked(prepared.permit)
        }) else { throw ScreenFirmwareDeviceInspectionError.bindingChanged }

        await testPause(.beforeFirmwareInspectionWrite)
        if prepared.expectsTextEvidence {
            do {
                for command in CDCDebugTextMapper.inspectionCommands(
                    includeDiagnostics: includeDiagnostics)
                {
                    try await writeFrame(
                        USBHDLCFrame(address: .debug, body: Data(command.utf8)),
                        to: prepared.connection, permit: prepared.permit)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !Self.isFencedWriteError(error) {
                    throw ScreenFirmwareDeviceInspectionError.writeFailed(error.localizedDescription)
                }
                throw ScreenFirmwareDeviceInspectionError.bindingChanged
            }
        }

        let control = CDCFirmwareControlEvidence(
            ota: try await requestOTAInspection(),
            identity: try await requestFirmwareIdentity()
        )
        await registration.box.provide(control: control)

        let inspection = try await registration.box.wait(timeout: firmwareInspectionTimeout)
        guard stateLock.withLock({
            currentFirmwareBindingLocked() == prepared.binding
        }) else {
            throw ScreenFirmwareDeviceInspectionError.bindingChanged
        }
        return inspection
    }

    private func requestOTAInspection() async throws -> USBOTAInspection {
        try await requestFirmwareControl(.otaInspect, decode: USBOTAInspection.init(fields:))
    }

    private func requestFirmwareIdentity() async throws -> USBFirmwareIdentity {
        try await requestFirmwareControl(.firmwareRead, decode: USBFirmwareIdentity.init(fields:))
    }

    /// A single firmware query at address 2. The reply is matched by request number and does not depend on the text reply at address 4.
    private func requestFirmwareControl<Value>(
        _ method: USBControlMethod,
        decode: (_ fields: [String: PluginLinkJSON]) throws -> Value
    ) async throws -> Value {
        do {
            return try decode(try await controlClient.request(method, timeout: firmwareInspectionTimeout))
        } catch let error as CDCControlMessageError {
            throw Self.inspectionError(error)
        } catch is USBFirmwareInspectionError {
            throw ScreenFirmwareDeviceInspectionError.writeFailed(
                "\(method.name) returned fields outside the firmware contract.")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !Self.isFencedWriteError(error) {
                throw ScreenFirmwareDeviceInspectionError.writeFailed(error.localizedDescription)
            }
            throw ScreenFirmwareDeviceInspectionError.bindingChanged
        }
    }

    /// A timeout means no evidence was obtained within the deadline; a disconnect and a missing handshake both indicate the binding has changed.
    private static func inspectionError(
        _ error: CDCControlMessageError
    ) -> ScreenFirmwareDeviceInspectionError {
        switch error {
        case .timeout: .responseTimeout
        case .disconnected, .helloRequired: .bindingChanged
        case .device(let failure):
            .writeFailed("\(failure.method) was rejected with \(failure.code).")
        case .malformed(let method):
            .writeFailed("\(method) returned a reply that is not a control message.")
        }
    }

    func restartCurrentDevice() async throws {
        let prepared = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            binding: SessionBinding,
            permit: CDCWritePermit
        ) in
            guard !firmwareMaintenance.isActive else {
                throw ScreenFirmwareDeviceRestartError.maintenanceActive
            }
            guard let connection, let binding = controllableFirmwareBindingLocked() else {
                throw ScreenFirmwareDeviceRestartError.deviceNotReady
            }
            let permit = try runtimeWritePermitLocked(for: connection)
            return (connection, binding, permit)
        }
        let registration = try inspectionHandler.beginRestart(binding: prepared.binding)
        defer { inspectionHandler.finishRestart(registration.box) }
        guard stateLock.withLock({
            currentFirmwareBindingLocked() == prepared.binding
                && permitMatchesCurrentOwnershipLocked(prepared.permit)
        }) else { throw ScreenFirmwareDeviceRestartError.bindingChanged }

        do {
            try await writeFrame(
                USBHDLCFrame(address: .debug, body: Data(CDCDebugTextMapper.firmwareRestartCommand.utf8)),
                to: prepared.connection, permit: prepared.permit)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if !Self.isFencedWriteError(error) {
                throw ScreenFirmwareDeviceRestartError.writeFailed(error.localizedDescription)
            }
            throw ScreenFirmwareDeviceRestartError.bindingChanged
        }

        try await registration.box.wait(timeout: firmwareInspectionTimeout)
    }

    public static func debugCommand(for input: ScreenInputEventKind) -> String? {
        CDCDebugTextMapper.debugCommand(for: input)
    }

    /// Write entry of the control message client: send one frame at address 2 with the runtime identity.
    private func writeControlFrame(_ data: Data) async throws {
        let registered = try stateLock.withLock { () throws -> (
            connection: any CDCConnection,
            permit: CDCWritePermit
        ) in
            guard let connection else { throw CDCTransportError.notConnected }
            return (connection, try runtimeWritePermitLocked(for: connection))
        }
        try await writer.write(data, to: registered.connection, permit: registered.permit, priority: .control)
    }

    private func runtimeWritePermit(for expectedConnection: any CDCConnection) throws -> CDCWritePermit {
        try stateLock.withLock { try runtimeWritePermitLocked(for: expectedConnection) }
    }

    private func ensureRuntimeAvailable() throws {
        try stateLock.withLock {
            guard !firmwareMaintenance.isActive else {
                throw CDCTransportError.runtimeSuspended
            }
        }
    }

    private func runtimeWritePermitLocked(
        for expectedConnection: any CDCConnection
    ) throws -> CDCWritePermit {
        guard connection === expectedConnection else { throw CDCTransportError.notConnected }
        guard !firmwareMaintenance.isActive else { throw CDCTransportError.runtimeSuspended }
        return CDCWritePermit(
            owner: .runtime,
            lifecycleEpoch: lifecycleEpoch,
            ownershipEpoch: ownershipEpoch,
            source: ObjectIdentifier(expectedConnection),
            generation: connectionGeneration
        )
    }

    private func acquireRuntimeAuthority() throws -> CDCRuntimeAuthoritySnapshot {
        try stateLock.withLock {
            guard !firmwareMaintenance.isActive else {
                throw CDCTransportError.runtimeSuspended
            }
            guard let connection,
                  let binding = currentSessionBindingLocked() else {
                throw CDCTransportError.notConnected
            }
            return CDCRuntimeAuthoritySnapshot(
                connection: connection,
                binding: binding,
                permit: try runtimeWritePermitLocked(for: connection),
                sequence: nextReportSequenceLocked()
            )
        }
    }

    private func runtimeAuthorityMatchesLocked(
        _ authority: CDCRuntimeAuthoritySnapshot
    ) -> Bool {
        connection === authority.connection
            && bindingMatchesLocked(authority.binding)
            && permitMatchesCurrentOwnershipLocked(authority.permit)
    }

    private func startReadLoop(connection: any CDCConnection) {
        readTask?.cancel()
        readTask = Task { [weak self] in
            guard let self else { return }
            for await data in connection.bytes { await handleBytes(data, from: connection) }
            guard !Task.isCancelled else { return }
            await handleConnectionFailure(connection, reason: "CDC serial stream ended.")
        }
    }

    private func startDiscoveryLoop() {
        discoveryTask?.cancel()
        discoveryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await self?.discoveryTick()
            }
        }
    }

    /// With no connection, rediscover the device once per second. A connected link is not probed: when idle both sides are silent,
    /// and link faults are exposed only by serial end, device removal, terminal I/O errors, and actual operation failures.
    func discoveryTick() async {
        let needsDiscovery = stateLock.withLock {
            running && !firmwareMaintenance.isActive && connection == nil
        }
        guard needsDiscovery else { return }
        await reconnect(reason: "CDC display is not connected.")
    }

    /// Hand the bytes read to the frame decoder, then dispatch by address. The decoder advances only inside `stateLock`,
    /// so a reset on connection change cannot interleave with the read loop.
    private func handleBytes(_ data: Data, from connection: any CDCConnection) async {
        let decoded = stateLock.withLock { () -> (generation: UInt64, frames: [USBHDLCFrame], rejected: UInt)? in
            guard self.connection === connection else { return nil }
            let rejectedBefore = frameDecoder.rejectedFrameCount
            let frames = frameDecoder.append(data)
            return (connectionGeneration, frames, frameDecoder.rejectedFrameCount - rejectedBefore)
        }
        guard let decoded else { return }
        if decoded.rejected > 0 {
            Self.transportLogger.notice(
                "Dropped \(decoded.rejected) frame(s) that failed pw_hdlc validation generation=\(decoded.generation)")
        }
        for frame in decoded.frames {
            await dispatch(frame, generation: decoded.generation, from: connection)
        }
    }

    private func dispatch(_ frame: USBHDLCFrame, generation: UInt64, from connection: any CDCConnection) async {
        guard stateLock.withLock({
            self.connection === connection && connectionGeneration == generation
        }) else { return }
        switch frame.address {
        case .deviceBusiness:
            handleDeviceBusinessFrame(
                frame.body, generation: generation, from: connection)
        case .controlMessage:
            controlClient.receive(frame.body) { [weak self] event in
                self?.handleControlEvent(
                    event, generation: generation, from: connection)
            }
        case .debug:
            await handleDebugLine(
                String(decoding: frame.body, as: UTF8.self), generation: generation, from: connection)
        case .audio:
            // Screen V6 record/playback goes through UAC2, and the business does not use this address.
            break
        case .maintenance:
            await handleMaintenanceFrame(frame.body, generation: generation, from: connection)
        }
    }

    /// Events the device sends on its own at address 2 belong only to the device business session of the current connection and current generation.
    private func handleControlEvent(
        _ event: USBControlMessageEvent,
        generation receivedGeneration: UInt64,
        from sourceConnection: any CDCConnection
    ) {
        guard event.target == USBTXBatteryControl.changedEvent.target,
              event.method == USBTXBatteryControl.changedEvent.name else { return }
        guard let battery = try? USBTXBattery(fields: event.fields) else {
            Self.transportLogger.notice(
                "TX battery event does not match the firmware layout generation=\(receivedGeneration, privacy: .public)")
            return
        }
        guard let binding = stateLock.withLock({
            currentSessionBindingLocked(source: sourceConnection, expectedGeneration: receivedGeneration)
        }) else { return }
        publishInbound(.txBattery(battery), binding: binding)
    }

    /// A frame at address 5 is the device's reply to a maintenance request, delivered only to the maintenance reservation of this connection and generation,
    /// or to an in-flight light status query (the two are mutually exclusive: while maintenance is active a light query cannot send frames).
    /// When it corresponds to neither, it is not delivered and only logged.
    private func handleMaintenanceFrame(
        _ body: Data,
        generation: UInt64,
        from sourceConnection: any CDCConnection
    ) async {
        do {
            let result = try USBMaintenanceCodec.decodeResult(body)
            let reservation = stateLock.withLock { () -> CDCFirmwareMaintenanceReservation? in
                guard connection === sourceConnection, connectionGeneration == generation else { return nil }
                return firmwareMaintenance.reservation
            }
            if let reservation {
                _ = await publishMaintenanceEvent(.result(result), reservation: reservation)
                return
            }
            if await lightStatusHandler.ingest(result) { return }
            Self.transportLogger.notice(
                "Maintenance result arrived without a maintenance reservation bytes=\(body.count, privacy: .public)")
        } catch {
            Self.transportLogger.notice(
                "Maintenance result does not match the firmware layout: \(String(describing: error), privacy: .public) generation=\(generation)")
        }
    }

    /// The first byte of the device business body is the type. Session identity, snapshot results, input state, navigation changes, and user actions are handled here,
    /// and other types are only logged.
    private func handleDeviceBusinessFrame(
        _ body: Data,
        generation: UInt64,
        from sourceConnection: any CDCConnection
    ) {
        guard let type = body.first, let businessType = USBDeviceBusinessType(rawValue: type) else { return }
        switch businessType {
        case .sessionIdentity:
            let waiting = stateLock.withLock { bindWaiter }
            guard let waiting else { return }
            do {
                let identity = try USBDeviceSession.decodeIdentity(body)
                guard identity.sessionID == waiting.sessionID else { return }
                waiting.response.record(.success(identity), receivedAt: DispatchTime.now().uptimeNanoseconds)
            } catch {
                Self.transportLogger.notice(
                    "Device session identity is malformed: \(String(describing: error), privacy: .public) generation=\(generation)")
            }
        case .snapshotCommitted, .snapshotRejected:
            guard let result = USBSnapshotResult(body: body) else {
                Self.transportLogger.notice(
                    "Snapshot result does not match the firmware layout bytes=\(body.count, privacy: .public) generation=\(generation)")
                return
            }
            publishSnapshotResult(result, generation: generation, from: sourceConnection)
        case .inputState, .navigationChange:
            handleDeviceInputFrame(businessType, body, generation: generation, from: sourceConnection)
        case .userAction:
            handleDeviceUserActionFrame(body, generation: generation, from: sourceConnection)
        case .soundAssetResult:
            handleSoundAssetResultFrame(body, generation: generation, from: sourceConnection)
        default:
            let typeHex = String(format: "%02x", type)
            Self.transportLogger.debug(
                "Device business frame has no handler type=0x\(typeHex, privacy: .public)")
        }
    }

    /// Input state and navigation changes belong only to the device business session of the current connection and current generation.
    private func handleDeviceInputFrame(
        _ type: USBDeviceBusinessType,
        _ body: Data,
        generation: UInt64,
        from sourceConnection: any CDCConnection
    ) {
        guard let binding = stateLock.withLock({
            currentSessionBindingLocked(source: sourceConnection, expectedGeneration: generation)
        }), runtimeGateway.isCurrent(binding) else { return }
        switch type {
        case .inputState:
            guard let report = USBInputReport(body: body) else {
                Self.transportLogger.notice(
                    "Input state does not match the firmware layout bytes=\(body.count, privacy: .public) generation=\(generation)")
                return
            }
            // During streaming the device's dashboard page does not consume input; keys and joystick go to the holder of the plugin display session.
            inboundChannel.publish(
                report,
                binding: binding,
                streaming: stateLock.withLock { displayMode == .streaming },
                pluginInput: { [pluginInputStream] in pluginInputStream.continuation.yield($0) })
        case .navigationChange:
            guard let change = USBNavigationChange(body: body) else {
                Self.transportLogger.notice(
                    "Navigation change does not match the firmware layout bytes=\(body.count, privacy: .public) generation=\(generation)")
                return
            }
            inboundChannel.publish(.navigationState(change.state), binding: binding)
        default:
            break
        }
    }

    /// User actions belong only to the device business session of the current connection and current generation.
    private func handleDeviceUserActionFrame(
        _ body: Data,
        generation: UInt64,
        from sourceConnection: any CDCConnection
    ) {
        guard let binding = stateLock.withLock({
            currentSessionBindingLocked(source: sourceConnection, expectedGeneration: generation)
        }), runtimeGateway.isCurrent(binding) else { return }
        guard let action = USBUserAction(body: body) else {
            Self.transportLogger.notice(
                "User action does not match the firmware layout bytes=\(body.count, privacy: .public) generation=\(generation)")
            return
        }
        guard let interaction = action.interaction else {
            Self.transportLogger.notice(
                "User action has no handler action=\(action.kind.rawValue, privacy: .public) operation=\(action.operationNumber, privacy: .public) task=\(action.taskID, privacy: .public) generation=\(generation)")
            return
        }
        if !inboundChannel.publishUserAction(interaction, binding: binding) {
            Self.transportLogger.debug(
                "User action already delivered action=\(action.kind.rawValue, privacy: .public) operation=\(action.operationNumber, privacy: .public) task=\(action.taskID, privacy: .public)")
        }
    }

    /// The terminal state of a sound-effect transaction belongs only to the device business session of the current connection and current generation.
    private func handleSoundAssetResultFrame(
        _ body: Data,
        generation: UInt64,
        from sourceConnection: any CDCConnection
    ) {
        guard let binding = stateLock.withLock({
            currentSessionBindingLocked(source: sourceConnection, expectedGeneration: generation)
        }), runtimeGateway.isCurrent(binding) else { return }
        guard let result = USBSoundAssetTransaction.result(from: body) else {
            Self.transportLogger.notice(
                "Sound asset result does not match the firmware layout bytes=\(body.count, privacy: .public) generation=\(generation)")
            return
        }
        let key = SoundAssetTransactionKey(slot: result.slot, requestID: result.requestID)
        guard let waiter = stateLock.withLock({ soundAssetWaiters[key] }) else {
            Self.transportLogger.debug(
                "Sound asset result matches no transaction slot=\(result.slot.rawValue, privacy: .public) request=\(result.requestID, privacy: .public)")
            return
        }
        waiter.record(.success(result), receivedAt: DispatchTime.now().uptimeNanoseconds)
    }

    /// Snapshot results belong only to the device business session of the current connection and current generation.
    private func publishSnapshotResult(
        _ result: USBSnapshotResult,
        generation: UInt64,
        from sourceConnection: any CDCConnection
    ) {
        let belongsToSession = stateLock.withLock {
            currentSessionBindingLocked(source: sourceConnection, expectedGeneration: generation) != nil
        }
        guard belongsToSession else { return }
        snapshotResultBroadcaster.publish(DisplaySnapshotResult(
            result: result,
            bindingGeneration: EndpointBindingGeneration(rawValue: generation)))
    }

    /// A frame at address 4 is a one-line reply from the device to a debug command, or a one-line diagnostic the device sends on its own.
    private func handleDebugLine(
        _ line: String,
        generation receivedGeneration: UInt64,
        from sourceConnection: any CDCConnection
    ) async {
        await testPause(.beforeDecodedLineHandling)
        if let reservation = stateLock.withLock({ () -> CDCFirmwareMaintenanceReservation? in
            guard connection === sourceConnection,
                  connectionGeneration == receivedGeneration else { return nil }
            return firmwareMaintenance.reservation
        }) {
            _ = await publishMaintenanceEvent(.line(line), reservation: reservation)
            return
        }
        let binding = stateLock.withLock {
            currentSessionBindingLocked(source: sourceConnection, expectedGeneration: receivedGeneration)
                ?? (recoveryModeReady
                    ? currentFirmwareBindingLocked(source: sourceConnection, expectedGeneration: receivedGeneration)
                    : nil)
        }
        guard let binding else { return }
        if line.hasPrefix("SVDBG:TXUSB ") {
            await txUSBStatusHandler.ingest(line)
            return
        }
        if line.hasPrefix("SVDBG:LED ") || line == "SVDBG:UNKNOWN LED"
            || line.hasPrefix("SVDBG:UNKNOWN LED ") {
            await boardLEDHandler.ingest(line, binding: binding)
            return
        }
        if let response = ScreenDebugLineParser.parse(line) {
            if case .inputDiagnostics(let diagnostics) = response {
                let delivery = stateLock.withLock { () -> ((@Sendable (ScreenDebugInputDiagnostics, EndpointBindingGeneration) -> Void), EndpointBindingGeneration)? in
                    guard let handler = inputDiagnosticsHandler,
                        let binding = currentSessionBindingLocked(source: sourceConnection, expectedGeneration: receivedGeneration) else { return nil }
                    return (handler, EndpointBindingGeneration(rawValue: binding.generation))
                }
                if let delivery { delivery.0(diagnostics.value, delivery.1) }
            }
            await handleInspectionLine(
                response,
                receivedGeneration: receivedGeneration,
                from: sourceConnection
            )
        }
    }

    /// Handshake on a new serial connection: `sys.protocol.hello` → `sys.protocol.list` → bind the device business session.
    /// Returns nil to mean the session is ready or has been superseded by a newer connection; otherwise returns the failure reason.
    private func startHandshake(
        connection: any CDCConnection,
        generation: UInt64,
        sessionID: UInt64
    ) {
        handshakeTask?.cancel()
        handshakeTask = Task { [weak self] in
            guard let self else { return }
            guard let detail = await self.performHandshake(
                connection: connection, generation: generation, sessionID: sessionID
            ) else { return }
            await self.handleHandshakeTimeout(
                connection, detail: detail, generation: generation, sessionID: sessionID
            )
        }
    }

    private func performHandshake(
        connection: any CDCConnection,
        generation: UInt64,
        sessionID: UInt64
    ) async -> String? {
        // CDC enumeration is ready before the Screen's control messages: resend hello at intervals on the same connection instead of repeatedly closing and reopening.
        var hello: [String: PluginLinkJSON]?
        for _ in 0..<10 {
            guard isCurrentConnection(connection, generation: generation) else { return nil }
            do {
                hello = try await controlClient.open(timeout: helloAttemptInterval)
            } catch CDCControlMessageError.timeout {
                continue
            } catch CDCControlMessageError.device(let failure) {
                return "sys.protocol.hello was rejected with \(failure.code)."
            } catch {
                await handleConnectionFailure(
                    connection, reason: error.localizedDescription, expectedGeneration: generation)
                return nil
            }
        }
        guard let hello,
              let modeName = Self.stringField(hello, "mode"),
              let mode = ScreenDeviceInfo.Mode(rawValue: modeName),
              let board = Self.stringField(hello, "board"),
              let firmwareVersion = Self.stringField(hello, "fw") else {
            return hello == nil ? "sys.protocol.hello was not answered." : "sys.protocol.hello is incomplete."
        }
        guard isCurrentConnection(connection, generation: generation) else { return nil }

        if mode == .recovery {
            let recoveryInfo = ScreenDeviceInfo(
                firmwareVersion: firmwareVersion, board: board, mode: .recovery)
            let accepted = stateLock.withLock { () -> UInt64? in
                guard running, self.connection === connection, connectionGeneration == generation,
                      !firmwareMaintenance.isActive else { return nil }
                recoveryModeReady = true
                lastDeviceInfo = recoveryInfo
                reconnectBackoffIndex = 0
                validatedPath = currentPath
                return generation
            }
            guard let accepted else { return nil }
            connectionStateBroadcaster.publish(ScreenConnectionState(
                phase: .degraded,
                deviceInfo: recoveryInfo,
                bindingGeneration: EndpointBindingGeneration(rawValue: accepted),
                reason: "Screen recovery mode is ready for firmware installation."
            ))
            return nil
        }

        let methods: [USBControlMethod]
        do {
            methods = try await controlClient.list()
        } catch {
            return "sys.protocol.list failed: \(error)."
        }
        guard isCurrentConnection(connection, generation: generation) else { return nil }

        let identity: USBDeviceSessionIdentity?
        do {
            identity = try await bindDeviceSession(sessionID: sessionID, connection: connection, generation: generation)
        } catch is CancellationError {
            return nil
        } catch {
            await handleConnectionFailure(connection, reason: error.localizedDescription, expectedGeneration: generation)
            return nil
        }
        guard let identity else { return "The device did not confirm its session identity." }
        guard identity.taskCapacity > 0 else { return "The device reported zero task capacity." }

        // The normal app's input return and semantic interaction are not negotiated and are fixed as available; settings sync follows the two settings methods enumerated.
        let advertisedMethods = Set(methods)
        let deviceInfo = ScreenDeviceInfo(
            firmwareVersion: firmwareVersion, board: board, mode: .application,
            taskCapacity: Int(identity.taskCapacity), controlMethods: advertisedMethods,
            supportsInputReturn: true,
            supportsConfigSyncV2: advertisedMethods.isSuperset(
                of: [USBScreenSettingsControl.read, USBScreenSettingsControl.apply]),
            supportsSemanticInteraction: true,
            soundAssetsSupported: true)
        let binding = stateLock.withLock { () -> SessionBinding? in
            guard running, self.connection === connection, connectionGeneration == generation,
                  self.sessionID == sessionID, !sessionReady, !firmwareMaintenance.isActive else { return nil }
            sessionReady = true
            recoveryModeReady = false
            lastDeviceInfo = deviceInfo
            controlMethods = advertisedMethods
            validatedPath = currentPath
            reconnectBackoffIndex = 0
            return SessionBinding(source: ObjectIdentifier(connection), sessionID: sessionID, generation: generation)
        }
        guard let binding else { return nil }
        await restoreDisplayModeAfterHandshake()
        await testPause(.beforePublication)
        guard runtimeGateway.isCurrent(binding) else { return nil }
        publishDisplayChannel()
        connectionStateBroadcaster.publish(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo,
            bindingGeneration: EndpointBindingGeneration(rawValue: generation)
        ))
        return nil
    }

    /// Read back the display mode after the handshake. Closing CDC does not make the device leave streaming; only a USB bus reset does: when the previous run
    /// left it streaming, the device is still showing the plugin picture, and here it is switched back to the dashboard page. A failure to read back or switch back does not block the device business session.
    private func restoreDisplayModeAfterHandshake() async {
        stateLock.withLock { isReestablishingDisplayMode = true }
        defer { stateLock.withLock { isReestablishingDisplayMode = false } }
        let readable = stateLock.withLock { controlMethods.contains(USBDisplayModeControl.read) }
        // A device that has not registered the display mode method cannot enter streaming, so what it shows is certainly the dashboard page.
        guard readable else {
            recordDisplayMode(.agentMonitor)
            return
        }
        let mode: USBDisplayMode
        do {
            mode = try await readDisplayMode()
        } catch is CancellationError {
            return
        } catch {
            Self.pluginDisplayLogger.error(
                "Display mode was not read after reconnect: \(String(describing: error), privacy: .public)")
            return
        }
        guard mode == .streaming else { return }
        do {
            try await DisplayModeTransition.settle(
                .agentMonitor,
                set: { try await self.setDisplayMode($0) },
                read: { try await self.readDisplayMode() },
                pause: { try await Task.sleep(for: $0) })
        } catch is CancellationError {
            return
        } catch {
            Self.pluginDisplayLogger.error(
                "Display mode was not restored to the agent monitor after reconnect: \(String(describing: error), privacy: .public)")
            return
        }
        Self.pluginDisplayLogger.notice("Display mode was returned to the agent monitor after reconnect")
    }

    /// Send the binding and wait for the identity echo. An identity echoing another session ID comes from an earlier binding; keep waiting for this one.
    private func bindDeviceSession(
        sessionID: UInt64,
        connection: any CDCConnection,
        generation: UInt64
    ) async throws -> USBDeviceSessionIdentity? {
        let frame = USBHDLCFrame(address: .deviceBusiness, body: USBDeviceSession.bindBody(sessionID: sessionID))
        for _ in 0..<10 {
            try Task.checkCancellation()
            let waiter = CDCTimedResponse<Result<USBDeviceSessionIdentity, CDCTransportError>>()
            let permit = try stateLock.withLock { () throws -> CDCWritePermit in
                guard self.connection === connection, connectionGeneration == generation else {
                    throw CDCTransportError.notConnected
                }
                bindWaiter = (sessionID, waiter)
                return try runtimeWritePermitLocked(for: connection)
            }
            defer {
                _ = stateLock.withLock { () -> Bool in
                    if bindWaiter?.response === waiter { bindWaiter = nil }
                    return true
                }
            }
            try await writeFrame(frame, to: connection, permit: permit)
            if let outcome = await waiter.wait(timeout: helloAttemptInterval) {
                return try outcome.get()
            }
        }
        return nil
    }

    private func isCurrentConnection(_ connection: any CDCConnection, generation: UInt64) -> Bool {
        stateLock.withLock { self.connection === connection && connectionGeneration == generation }
    }

    private static func stringField(_ fields: [String: PluginLinkJSON], _ key: String) -> String? {
        if case .string(let value)? = fields[key] { return value }
        return nil
    }

    private func reconnect(
        reason: String,
        lifecycleEpoch expectedEpoch: UInt64? = nil,
        expectedPermit: CDCWritePermit? = nil,
        expectedGeneration: UInt64? = nil
    ) async {
        guard let epoch = stateLock.withLock({ () -> UInt64? in
            let epoch = lifecycleEpoch
            guard running,
                  expectedEpoch == nil || expectedEpoch == epoch,
                  expectedGeneration == nil || connectionGeneration == expectedGeneration,
                  expectedPermit.map(permitMatchesCurrentOwnershipLocked) ?? true,
                  reconnectInProgressEpoch != epoch else { return nil }
            reconnectInProgressEpoch = epoch
            return epoch
        }) else { return }
        defer {
            stateLock.withLock {
                if reconnectInProgressEpoch == epoch { reconnectInProgressEpoch = nil }
            }
        }

        await ownershipTransitionLock.acquire(priority: .control)
        guard stateLock.withLock({ () -> Bool in
            guard running, lifecycleEpoch == epoch,
                  expectedGeneration == nil || connectionGeneration == expectedGeneration else { return false }
            guard let expectedPermit else { return true }
            return permitMatchesCurrentOwnershipLocked(expectedPermit)
        }) else {
            await ownershipTransitionLock.release()
            return
        }

        let reset = stateLock.withLock { () -> (
            accepted: Bool,
            connection: (any CDCConnection)?,
            reservation: CDCFirmwareMaintenanceReservation?,
            lifecycleEpoch: UInt64,
            ownershipEpoch: UInt64,
            generation: UInt64,
            invalidation: SessionInvalidation?
        ) in
            guard running, lifecycleEpoch == epoch,
                  expectedGeneration == nil || connectionGeneration == expectedGeneration,
                  expectedPermit.map(permitMatchesCurrentOwnershipLocked) ?? true else {
                return (false, nil, nil, lifecycleEpoch, ownershipEpoch, connectionGeneration, nil)
            }
            let current = connection
            connection = nil
            let invalidation = clearSessionLocked(
                preservingCurrentPath: firmwareMaintenance.isActive
            )
            return (
                true,
                current,
                firmwareMaintenance.reservation,
                lifecycleEpoch,
                ownershipEpoch,
                connectionGeneration,
                invalidation
            )
        }
        guard reset.accepted else {
            await ownershipTransitionLock.release()
            return
        }
        Self.transportLogger.notice("HostLink reconnect generation=\(reset.generation) reason=\(reason, privacy: .public)")
        // The per-second retry for "no device" is not a link event; only when a connection was actually torn down is the verdict recorded.
        if reset.connection != nil {
            CDCLinkDiagnostics.shared.incident(
                cause: CDCLinkFailureCause(reason: reason),
                reason: reason
            )
        }
        if let expectedGeneration {
            connectionStateBroadcaster.publish(ScreenConnectionState(
                phase: .disconnected,
                bindingGeneration: EndpointBindingGeneration(rawValue: expectedGeneration),
                reason: reason
            ))
        }
        readTask?.cancel()
        handshakeTask?.cancel()
        finishSessionInvalidation(reset.invalidation!)
        _ = await writer.invalidate(
            lifecycleEpoch: reset.lifecycleEpoch,
            ownershipEpoch: reset.ownershipEpoch,
            generation: reset.generation
        )
        // The half frame of the old connection must not enter the new connection.
        stateLock.withLock { frameDecoder.reset() }
        await reset.connection?.close()
        if let reservation = reset.reservation,
           !(await publishMaintenanceEvent(
               .disconnected(reason: reason),
               reservation: reservation,
               ownershipTransitionHeld: true
           )) {
            await ownershipTransitionLock.release()
            return
        }
        guard stateLock.withLock({ running && lifecycleEpoch == epoch }) else {
            await ownershipTransitionLock.release()
            return
        }
        let candidates = discoverPaths()
        let selectedPath = stateLock.withLock { () -> String? in
            if let reservation = firmwareMaintenance.reservation {
                return candidates.contains(reservation.expectedPath) ? reservation.expectedPath : nil
            }
            return selectPathLocked(from: candidates)
        }
        guard let path = selectedPath else {
            let message = reset.reservation.map {
                "Waiting for the reserved CDC endpoint at \($0.expectedPath)."
            } ?? "No CDC display serial device found."
            connectionStateBroadcaster.publish(ScreenConnectionState(phase: .disconnected, reason: message))
            if let reservation = reset.reservation {
                guard await publishMaintenanceEvent(
                    .disconnected(reason: message),
                    reservation: reservation,
                    ownershipTransitionHeld: true
                ) else {
                    await ownershipTransitionLock.release()
                    return
                }
            }
            await ownershipTransitionLock.release()
            if reset.reservation != nil {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    await self?.reconnect(reason: message, lifecycleEpoch: epoch)
                }
            }
            return
        }

        connectionStateBroadcaster.publish(ScreenConnectionState(phase: .connecting, reason: path))
        let next = makeConnection(path)
        let opening = stateLock.withLock { () -> (
            lifecycleEpoch: UInt64,
            ownershipEpoch: UInt64,
            generation: UInt64,
            reservationID: UUID?,
            ownershipLease: POSIXCDCPortOwnershipLease?
        ) in
            (
                lifecycleEpoch,
                ownershipEpoch,
                connectionGeneration,
                firmwareMaintenance.reservation?.id,
                firmwareMaintenance.ownershipLease
            )
        }
        await ownershipTransitionLock.release()
        do {
            if let lease = opening.ownershipLease,
               let transferable = next as? any CDCConnectionOwnershipTransfer {
                try transferable.installBorrowedOwnershipLease(lease)
            }
            try await next.open()
            await ownershipTransitionLock.acquire(priority: .control)
            guard stateLock.withLock({
                running
                    && lifecycleEpoch == opening.lifecycleEpoch
                    && ownershipEpoch == opening.ownershipEpoch
                    && connectionGeneration == opening.generation
                    && firmwareMaintenance.matches(reservationID: opening.reservationID)
            }) else {
                await next.close()
                await ownershipTransitionLock.release()
                return
            }

            let nextGeneration = opening.generation &+ 1
            let reservation = stateLock.withLock { firmwareMaintenance.reservation }
            let activated: Bool
            if let reservation {
                activated = await writer.activateMaintenance(
                    reservationID: reservation.id,
                    lifecycleEpoch: opening.lifecycleEpoch,
                    ownershipEpoch: opening.ownershipEpoch,
                    source: ObjectIdentifier(next),
                    generation: nextGeneration
                )
            } else {
                activated = await writer.activateRuntime(
                    lifecycleEpoch: opening.lifecycleEpoch,
                    ownershipEpoch: opening.ownershipEpoch,
                    source: ObjectIdentifier(next),
                    generation: nextGeneration
                )
            }
            precondition(activated, "CDC writer ownership regressed during reconnect.")

            guard let installation = stateLock.withLock({ () -> (
                generation: UInt64,
                sessionID: UInt64,
                reservation: CDCFirmwareMaintenanceReservation?,
                lifecycleEpoch: UInt64,
                ownershipEpoch: UInt64,
                source: ObjectIdentifier
            )? in
                guard running,
                      lifecycleEpoch == opening.lifecycleEpoch,
                      ownershipEpoch == opening.ownershipEpoch,
                      connectionGeneration == opening.generation,
                      firmwareMaintenance.matches(reservationID: opening.reservationID) else { return nil }
                connectionGeneration = nextGeneration
                CDCLinkDiagnostics.shared.begin(generation: nextGeneration)
                reportSequence = 1
                sessionID = Self.makeSessionID()
                connection = next
                currentPath = path
                return (
                    connectionGeneration,
                    sessionID,
                    firmwareMaintenance.reservation,
                    lifecycleEpoch,
                    ownershipEpoch,
                    ObjectIdentifier(next)
                )
            }) else {
                await next.close()
                await ownershipTransitionLock.release()
                return
            }
            // A new serial connection corresponds to a brand-new control message session on the device side: the request number restarts from hello.
            controlClient.reset()
            connectionStateBroadcaster.publish(ScreenConnectionState(
                phase: installation.reservation == nil ? .connecting : .degraded,
                bindingGeneration: EndpointBindingGeneration(rawValue: installation.generation),
                reason: path
            ))
            startReadLoop(connection: next)
            if let reservation = installation.reservation {
                guard await publishMaintenanceEvent(
                    .connected(path: path),
                    reservation: reservation,
                    ownershipTransitionHeld: true
                ) else {
                    await ownershipTransitionLock.release()
                    return
                }
            } else {
                startHandshake(
                    connection: next,
                    generation: installation.generation,
                    sessionID: installation.sessionID
                )
            }
        } catch {
            await next.close()
            await ownershipTransitionLock.acquire(priority: .control)
            let retry = stateLock.withLock { () -> CDCFirmwareMaintenanceReservation? in
                guard running,
                      lifecycleEpoch == opening.lifecycleEpoch,
                      ownershipEpoch == opening.ownershipEpoch,
                      connectionGeneration == opening.generation,
                      firmwareMaintenance.matches(reservationID: opening.reservationID) else { return nil }
                return firmwareMaintenance.reservation
            }
            if stateLock.withLock({ running && lifecycleEpoch == opening.lifecycleEpoch }) {
                connectionStateBroadcaster.publish(ScreenConnectionState(phase: .failed, reason: error.localizedDescription))
            }
            await ownershipTransitionLock.release()
            if retry != nil {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    await self?.reconnect(
                        reason: "Reserved CDC endpoint open failed: \(error.localizedDescription)",
                        lifecycleEpoch: opening.lifecycleEpoch
                    )
                }
            }
            return
        }
        await ownershipTransitionLock.release()
        _ = reason
    }

    /// Cleanup for a failed handshake: publish disconnect, wait per backoff, then reconnect. Do nothing when the session has been superseded or is already ready in the meantime.
    private func handleHandshakeTimeout(
        _ failed: any CDCConnection,
        detail: String,
        generation: UInt64,
        sessionID: UInt64
    ) async {
        let reason = "Screen handshake timed out: \(detail)"
        let delays = [250, 500, 1_000, 2_000, 5_000]
        let delay = stateLock.withLock { () -> Int? in
            guard running,
                  connection === failed,
                  connectionGeneration == generation,
                  self.sessionID == sessionID,
                  !sessionReady, !recoveryModeReady else { return nil }
            if validatedPath == currentPath { validatedPath = nil }
            let value = delays[min(reconnectBackoffIndex, delays.count - 1)]
            reconnectBackoffIndex = min(reconnectBackoffIndex + 1, delays.count - 1)
            self.sessionID = 0
            return value
        }
        guard let delay else { return }
        connectionStateBroadcaster.publish(ScreenConnectionState(
            phase: .disconnected,
            bindingGeneration: EndpointBindingGeneration(rawValue: generation),
            reason: reason
        ))
        try? await Task.sleep(for: .milliseconds(delay))
        guard !Task.isCancelled else { return }
        let timeoutStillCurrent = stateLock.withLock {
            running
                && connection === failed
                && connectionGeneration == generation
                && self.sessionID == 0
                && !sessionReady
        }
        guard timeoutStillCurrent else { return }
        await reconnect(reason: reason)
    }

    private func handleConnectionFailure(
        _ failed: any CDCConnection,
        reason: String,
        expectedPermit: CDCWritePermit? = nil,
        expectedGeneration: UInt64? = nil
    ) async {
        guard let permit = stateLock.withLock({ () -> CDCWritePermit? in
            guard running, connection === failed else { return nil }
            if let expectedGeneration, connectionGeneration != expectedGeneration {
                return nil
            }
            if let expectedPermit, !permitMatchesCurrentOwnershipLocked(expectedPermit) {
                return nil
            }
            return expectedPermit ?? CDCWritePermit(
                owner: firmwareMaintenance.reservation.map { .maintenance($0.id) } ?? .runtime,
                lifecycleEpoch: lifecycleEpoch,
                ownershipEpoch: ownershipEpoch,
                source: ObjectIdentifier(failed),
                generation: connectionGeneration
            )
        }) else { return }
        await reconnect(
            reason: reason,
            lifecycleEpoch: permit.lifecycleEpoch,
            expectedPermit: permit,
            expectedGeneration: permit.generation
        )
    }

    private func permitMatchesCurrentOwnershipLocked(_ permit: CDCWritePermit) -> Bool {
        guard lifecycleEpoch == permit.lifecycleEpoch,
              ownershipEpoch == permit.ownershipEpoch,
              connectionGeneration == permit.generation,
              let connection,
              ObjectIdentifier(connection) == permit.source else { return false }
        switch permit.owner {
        case .runtime:
            return !firmwareMaintenance.isActive
        case .maintenance(let reservationID):
            return firmwareMaintenance.matches(reservationID: reservationID)
        case .disconnected:
            return false
        }
    }

    private func publishMaintenanceEvent(
        _ event: FirmwareMaintenanceSessionEvent,
        reservation: CDCFirmwareMaintenanceReservation,
        ownershipTransitionHeld: Bool = false
    ) async -> Bool {
        guard reservation.publish(event) != .enqueued else { return true }
        guard reservation.claimTerminalTransition() else { return false }
        if !ownershipTransitionHeld {
            await ownershipTransitionLock.acquire(priority: .control)
        }
        let failed = stateLock.withLock { () -> (
            reservation: CDCFirmwareMaintenanceReservation,
            connection: (any CDCConnection)?,
            ownershipLease: POSIXCDCPortOwnershipLease?,
            lifecycleEpoch: UInt64,
            ownershipEpoch: UInt64,
            generation: UInt64,
            invalidation: SessionInvalidation
        )? in
            guard let current = firmwareMaintenance.reservation(matching: reservation.id) else { return nil }
            maintenancePublicationFailures += 1
            ownershipEpoch &+= 1
            let connection = self.connection
            self.connection = nil
            let removed = firmwareMaintenance.remove(reservationID: current.id)!
            let invalidation = clearSessionLocked()
            if reconnectInProgressEpoch == lifecycleEpoch {
                reconnectInProgressEpoch = nil
            }
            return (
                removed.reservation,
                connection,
                removed.ownershipLease,
                lifecycleEpoch,
                ownershipEpoch,
                connectionGeneration,
                invalidation
            )
        }
        guard let failed else {
            if !ownershipTransitionHeld {
                await ownershipTransitionLock.release()
            }
            return false
        }
        readTask?.cancel()
        handshakeTask?.cancel()
        readTask = nil
        handshakeTask = nil
        finishSessionInvalidation(failed.invalidation)
        _ = await writer.invalidate(
            lifecycleEpoch: failed.lifecycleEpoch,
            ownershipEpoch: failed.ownershipEpoch,
            generation: failed.generation
        )
        await failed.connection?.close()
        failed.ownershipLease?.release()
        failed.reservation.finish()
        let reason = "Firmware maintenance event publication failed; session is fenced."
        connectionStateBroadcaster.publish(ScreenConnectionState(
            phase: .disconnected,
            bindingGeneration: EndpointBindingGeneration(rawValue: failed.generation),
            reason: reason
        ))
        startDiscoveryLoop()
        if !ownershipTransitionHeld {
            await ownershipTransitionLock.release()
            await reconnect(reason: reason, lifecycleEpoch: failed.lifecycleEpoch)
        }
        return false
    }

    private func handleInspectionLine(
        _ response: ScreenDebugLine,
        receivedGeneration: UInt64,
        from sourceConnection: any CDCConnection
    ) async {
        switch response {
        case .restartAcknowledged:
            guard let binding = stateLock.withLock({ () -> SessionBinding? in
                currentFirmwareBindingLocked(
                    source: sourceConnection,
                    expectedGeneration: receivedGeneration
                )
            }), let box = inspectionHandler.restartBox(matching: binding) else { return }
            await box.acknowledge()
            return
        case .deviceID, .uiAssets, .uiOTASlot, .micDiagnostics, .deviceUptime, .inputDiagnostics, .perfDiagnostics, .hostLinkStatus, .hostLinkCounters, .hostLinkPipeline:
            break
        }
        guard let binding = stateLock.withLock({ () -> SessionBinding? in
            currentFirmwareBindingLocked(
                source: sourceConnection,
                expectedGeneration: receivedGeneration
            )
        }), let box = inspectionHandler.inspectionBox(matching: binding) else { return }
        await box.ingest(response)
    }
    private func nextReportSequence() -> UInt16 {
        stateLock.withLock { nextReportSequenceLocked() }
    }

    private func nextReportSequenceLocked() -> UInt16 {
        let current = reportSequence
        reportSequence = current == .max ? 1 : current + 1
        return current
    }

    private func selectPathLocked(from candidates: [String]) -> String? {
        if let configuredPath { return configuredPath }
        if let validatedPath, candidates.contains(validatedPath) { return validatedPath }
        guard !candidates.isEmpty else { return nil }
        // The candidate order is given by the discovery layer (normal app first, Recovery after); here only rotation is done.
        let path = candidates[discoveryCandidateIndex % candidates.count]
        discoveryCandidateIndex = (discoveryCandidateIndex + 1) % candidates.count
        return path
    }

    private func currentSessionBindingLocked(
        source: (any CDCConnection)? = nil,
        expectedGeneration: UInt64? = nil
    ) -> SessionBinding? {
        guard let connection, sessionReady, sessionID != 0,
              source == nil || connection === source,
              expectedGeneration == nil || connectionGeneration == expectedGeneration else { return nil }
        return SessionBinding(
            source: ObjectIdentifier(connection),
            sessionID: sessionID,
            generation: connectionGeneration
        )
    }

    private func currentFirmwareBindingLocked(
        source: (any CDCConnection)? = nil,
        expectedGeneration: UInt64? = nil
    ) -> SessionBinding? {
        guard let connection, sessionID != 0,
              source == nil || connection === source,
              expectedGeneration == nil || connectionGeneration == expectedGeneration else { return nil }
        return SessionBinding(
            source: ObjectIdentifier(connection),
            sessionID: sessionID,
            generation: connectionGeneration
        )
    }

    /// Binding shared by firmware inspection, reboot, and health queries: the normal app uses the session binding, and a standalone Recovery uses the firmware binding.
    private func controllableFirmwareBindingLocked() -> SessionBinding? {
        currentSessionBindingLocked() ?? (recoveryModeReady ? currentFirmwareBindingLocked() : nil)
    }

    private func bindingMatchesLocked(_ binding: SessionBinding) -> Bool {
        currentSessionBindingLocked() == binding
    }

    @discardableResult
    private func publishInbound(
        _ event: ScreenInboundEvent,
        binding: SessionBinding
    ) -> Bool {
        guard runtimeGateway.isCurrent(binding) else { return false }
        inboundChannel.publish(event, binding: binding)
        return true
    }

    /// Waiters taken away at session cleanup, to be settled outside `stateLock`.
    private struct SessionInvalidation {
        var bindWaiter: CDCTimedResponse<Result<USBDeviceSessionIdentity, CDCTransportError>>?
        var soundAssetWaiters: [
            SoundAssetTransactionKey:
                CDCTimedResponse<Result<USBSoundAssetResult, CDCTransportError>>
        ] = [:]
    }

    private func clearSessionLocked(
        preservingCurrentPath: Bool = false
    ) -> SessionInvalidation {
        sessionID = 0
        sessionReady = false
        recoveryModeReady = false
        lastDeviceInfo = nil
        controlMethods = []
        displayMode = nil
        var invalidation = SessionInvalidation()
        invalidation.bindWaiter = bindWaiter?.response
        bindWaiter = nil
        invalidation.soundAssetWaiters = soundAssetWaiters
        soundAssetWaiters.removeAll()
        if !preservingCurrentPath { currentPath = nil }
        return invalidation
    }

    private func finishSessionInvalidation(_ invalidation: SessionInvalidation) {
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        invalidation.bindWaiter?.record(
            .failure(.notConnected), receivedAt: receivedAt)
        for waiter in invalidation.soundAssetWaiters.values {
            waiter.record(.failure(.notConnected), receivedAt: receivedAt)
        }
        if let response = boardLEDHandler.invalidate() {
            Task { await response.resolve(.failure(.disconnected)) }
        }
        if let response = txUSBStatusHandler.invalidate() {
            Task { await response.resolve(.failure(ControllerUSBCheckError.notConnected)) }
        }
        if let response = lightStatusHandler.invalidate() {
            Task { await response.resolve(.failure(MicFirmwareTransportError.disconnected("CDC session invalidated"))) }
        }
        inboundChannel.reset()
        let pendingInspection = inspectionHandler.invalidate()
        if let inspection = pendingInspection.inspection {
            Task { await inspection.finish(.bindingChanged) }
        }
        if let restart = pendingInspection.restart {
            Task { await restart.finish(.bindingChanged) }
        }
    }

    private static func makeSessionID() -> UInt64 {
        var value = UInt64.random(in: 1...UInt64.max)
        if value == 0 { value = 1 }
        return value
    }

    /// Errors of the write-permit-invalidated kind mean the binding changed generation, the runtime paused, or the local write was revoked; they are not link faults.
    static func isFencedWriteError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if error is CDCWriterError { return true }
        guard let transportError = error as? CDCTransportError else { return false }
        switch transportError {
        case .maintenanceSessionReleased, .runtimeSuspended, .staleWrite:
            return true
        case .notConnected, .maintenanceSessionBusy, .unsupportedCapability,
             .invalidControlPayload, .reliableTimeout, .soundAssetFailed:
            return false
        }
    }

}

/// Test pause point on concurrent paths: assembled only by tests via `installTestPauseHandler`,
/// and the production runtime has no handler.
enum CDCTransportPausePoint: Sendable, Equatable {
    case beforePublication
    case beforeProjectionTransmission
    case beforeDecodedLineHandling
    case beforeRuntimeWrite
    case beforeFirmwareInspectionWrite
}

public enum CDCTransportError: Error, Equatable, Sendable {
    case notConnected
    case maintenanceSessionBusy
    case maintenanceSessionReleased
    case runtimeSuspended
    case staleWrite
    case unsupportedCapability
    case invalidControlPayload
    case reliableTimeout
    /// The sound-effect transaction ended by the device with an error code; the connection remains usable.
    case soundAssetFailed(Int32)
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
