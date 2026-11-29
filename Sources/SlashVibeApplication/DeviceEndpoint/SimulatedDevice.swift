import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Firmware rendering library capabilities borrowed by the simulated device screen: mirror session on/off, feeding snapshot transactions, reading intents, and delivering physical input.
/// Only the device's vocabulary is spoken here (physical key edges, joystick directions); what a key means on a dashboard page and what format an intent has
/// are converted by the adapter (`DeviceFirmwareRenderer`) according to the firmware.
@MainActor
public protocol DeviceMirrorRenderer: AnyObject {
    /// Open the device mirror session: the receiver's channel and session reset; the next one must be a full snapshot.
    func beginDeviceMirrorSession()
    /// Reset the device mirror session: the rendering library returns to the JSON channel, which takes effect for the Settings page preview picture.
    func resetDeviceMirrorSession()
    /// Feed a V6 snapshot transaction; returns whether the rendering library accepted it.
    func submit(downlink payload: Data, frameSequence: UInt64) -> Bool
    /// Fetch one firmware intent (open a session, answer a pending question), already a device-semantic interaction; nil when there is none.
    func takeIntent() -> ScreenSemanticInteractionAction?
    /// Whether the firmware is currently on the detail page, and the detail page's task (0 = none).
    func isShowingDetail() -> Bool
    func focusedTaskID() -> UInt64
    /// The dashboard page receives one physical key edge from the device; a key edge the page does not consume has no effect.
    func key(_ kind: ScreenPhysicalInputKind)
    /// The dashboard page receives one joystick direction change from the device; return-to-center counts as one too.
    func joystick(_ direction: ScreenJoystickDirection)
}

/// Things the simulated device cannot do.
enum SimulatedDeviceError: Error {
    /// An input command the real device does not support either.
    case unsupportedInputCommand(ScreenInputEventKind)
}

/// Simulated device: acts as a SlashVibe device endpoint on the Mac. To the host it is one device on several ports — transport, projection publishing, and plugin input:
/// keys, joystick, and on-screen intents in the window are upstream events, and the dashboard snapshot is composed through `USBSnapshotTransactionChain`
/// (the same transaction chain as the real device link) into V6 snapshot transactions fed to the firmware rendering library, so on the device side, from CRC, result digest, and version chain to
/// the task pool, it is byte-for-byte identical to the real device. This is one branch of publish-subscribe and does not go through fragmentation, acknowledgements, and retransmission — the rendering library is an in-process call
/// with no serial line that can drop frames; when rejected, the baseline is dropped and the next one sends a full rebuild. Non-dashboard modes such as voice have no dashboard transaction,
/// and the mirror keeps the last committed picture.
///
/// The firmware rendering library is an in-process singleton and serves only one screen at a time. While the simulated device window is showing it belongs to it: only then is the mirror session opened
/// and snapshots sent, and when it takes over the rendering library the latest dashboard is resent so the picture catches up immediately; when the window collapses the session is reset and the Settings page preview is handed back.
/// While the simulated device is the current device endpoint, snapshots are published by the coordinator; after yielding to the real device, if the window is still showing, snapshots are fed directly from the dashboard snapshot,
/// read-only monitoring.
///
/// The joystick's left and right are handled locally by the firmware and the host sees them only in input diagnostics: the mirror does not go through the firmware's action input port,
/// so each direction change handed to it is recorded here as one commit, and reported only when a request arrives.
///
/// The window's keys, joystick, and keyboard are this device's physical input, and their destination follows `DeviceInputDispatch`, the same rule as the real device:
/// during a dashboard page they enter the host inbound events and drive the firmware picture — that is the device's own dashboard page consuming input; when the display surface has
/// a plugin display session (during streaming) they go to the plugin and do not drive the firmware picture. Key 4 goes only to the host in both modes. The display surface
/// entering and leaving streaming is learned through `displayModeChanged`.
///
/// The microphone and speaker are this device's sockets: the input device the user selects in the window serves as the device microphone, and the selected output
/// device serves as the speaker (`SimulatedDeviceAudio`); the firmware's cue sounds play through `speaker`.
@MainActor
public final class SimulatedDevice: SimulatedEndpointLifecycle {
    /// Capacity of the firmware's task catalog in the rendering library (SLASHVIBE_TASK_CATALOG_CAPACITY).
    nonisolated static let taskCapacity = 32

    /// Device facts of the simulated device. The transport type is loopback: it is inside the host process, with no controller, battery, or firmware to read.
    /// The screen size is the picture size of the firmware rendering library (`DeviceFirmwareRenderer.width` / `height`).
    nonisolated static let facts = ScreenDeviceInfo(
        deviceID: "SlashVibe-Simulator",
        firmwareVersion: "mirror",
        board: "simulator",
        taskCapacity: taskCapacity,
        screenWidth: 800,
        screenHeight: 480,
        transportKind: .loopback,
        supportsInputReturn: true,
        supportsConfigSyncV2: false,
        supportsSemanticInteraction: true,
        soundAssetsSupported: false)

    public nonisolated var inboundEvents: AsyncStream<ScreenInboundObservation> { inboundHub.subscribe(.unbounded) }
    public nonisolated var connectionStates: AsyncStream<ScreenConnectionState> {
        connectionHub.subscribe(.bufferingNewest(1))
    }
    public nonisolated var commits: AsyncStream<DisplayProjectionCommit> { commitHub.subscribe(.unbounded) }
    public nonisolated var inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation> {
        diagnosticsHub.subscribe(.bufferingOldest(256))
    }
    public nonisolated var pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent> {
        pluginInputHub.subscribe(.bufferingOldest(256))
    }
    public nonisolated var deviceInfo: ScreenDeviceInfo { Self.facts }
    public nonisolated let supportsFragmentation = false
    public nonisolated let supportsBidirectionalEvents = true

    private nonisolated let inboundHub = EndpointStreamFanout<ScreenInboundObservation>()
    private nonisolated let connectionHub = EndpointStreamFanout<ScreenConnectionState>(retainsLatest: true)
    private nonisolated let commitHub = EndpointStreamFanout<DisplayProjectionCommit>()
    private nonisolated let diagnosticsHub = EndpointStreamFanout<ScreenDebugInputDiagnosticsObservation>()
    private nonisolated let pluginInputHub = EndpointStreamFanout<DevicePluginDisplayInputEvent>()

    private let renderer: (any DeviceMirrorRenderer)?
    // The Application layer does not depend on Infrastructure's logging implementation (SlashVibeLog lives there); logging is injected as a closure.
    private let log: @Sendable (String, LogLevel) -> Void
    /// The simulated device's speaker (the output device the user selected), from which the firmware's cue sounds are emitted; cue sounds are dropped when there is none.
    public let speaker: (any DevicePluginSpeakerSinkPort)?
    private var chain = USBSnapshotTransactionChain()
    /// Binding generation while it is the current device endpoint; nil after yielding, and upstream events are dropped accordingly.
    private var bindingGeneration: EndpointBindingGeneration?
    private var inputSequence: UInt8 = 0
    /// Diagnostic count of the firmware action input queue; the mirror consumes on the spot, so the commit count equals the consume count.
    private var acceptedInputCount: UInt32 = 0
    private var lastAcceptedInput: UInt32 = 0
    /// Where device input goes, plus the event number and input generation handed to the plugin; built from scratch on takeover, corresponding to the real device's connection generation change.
    private var inputDispatch = DeviceInputDispatch()
    /// A display session with a plugin on the display surface (during streaming): the device's keys and joystick belong to the plugin.
    private var isStreaming = false
    /// Inputs held at this moment: the press edges of keys 2 and 3 and the joystick's current direction. When the release is not received, a release is re-sent based on this
    /// (`endSustainedInput`). Holding of the voice key is wrapped up by the window's own gesture and is not recorded here.
    private var heldKeys: Set<ScreenPhysicalInputKind> = []
    private var heldJoystickDirection: ScreenJoystickDirection = .center
    /// Transaction number of the most recent transaction accepted by the rendering library. A firmware intent carries the transaction number it is based on, from which it judges whether the intent is stale.
    private var acceptedSnapshotNumber: UInt64?
    private var navigation = DisplayNavigationState(page: .list)
    private var lastDetailTaskID: UInt64 = 0
    private var latest: DisplaySnapshot?
    private var ownsRenderer = false
    private var subscriptions = Set<AnyCancellable>()

    public init(
        renderer: (any DeviceMirrorRenderer)?,
        speaker: (any DevicePluginSpeakerSinkPort)? = nil,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.renderer = renderer
        self.speaker = speaker
        self.log = log
    }

    public func start() async {}
    public func stop() async {}

    // MARK: - Endpoint takeover and yield

    public func activate(bindingGeneration: EndpointBindingGeneration) async {
        self.bindingGeneration = bindingGeneration
        // The input destination and generation are built from scratch with the new binding: inputs held when yielding in the previous round are no longer continuous and do not count as held.
        inputDispatch = DeviceInputDispatch()
        isStreaming = false
        heldKeys = []
        heldJoystickDirection = .center
        connectionHub.yield(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo, bindingGeneration: bindingGeneration))
        // A new session starts from a full snapshot: the first publication after the coordinator is ready lands on a clean transaction chain.
        if ownsRenderer { reopenMirrorSession() }
    }

    public func deactivate() async {
        guard let bindingGeneration else { return }
        // After yielding the window is read-only and cannot wait for the user's release: held inputs return to released before the endpoint is given up.
        endSustainedInput()
        self.bindingGeneration = nil
        connectionHub.yield(ScreenConnectionState(
            phase: .disconnected, bindingGeneration: bindingGeneration))
        // After yielding to the real device, if the window is still showing it becomes read-only monitoring: snapshots are no longer published by the coordinator and are fed directly from the dashboard snapshot.
        if ownsRenderer { reopenMirrorSession() }
    }

    // MARK: - Projection publishing

    public func publish(_ envelope: DisplayProjectionEnvelope) async -> DisplayProjectionReceipt {
        // During an endpoint switch the coordinator may still hold an old generation: this snapshot belongs to a binding that has already yielded.
        guard envelope.bindingGeneration == bindingGeneration else { return .superseded }
        switch submit(envelope.snapshot) {
        case .noScreen: return .screenUnavailable
        case .unchanged: return .unchanged
        case .rejected: return .rejected
        case .applied:
            commitHub.yield(.applied(sequence: envelope.snapshot.sequence, snapshot: envelope.snapshot))
            return .submitted
        }
    }

    private enum MirrorSubmission {
        case applied
        case unchanged
        case rejected
        case noScreen
    }

    /// Compose the dashboard snapshot into a transaction and feed it to the rendering library. Coordinator publishing and read-only monitoring's direct feed share the same transaction chain.
    private func submit(_ snapshot: DisplaySnapshot) -> MirrorSubmission {
        guard let renderer else { return .noScreen }
        let transaction: USBSnapshotTransaction
        do {
            guard case .transaction(let made) = try chain.makeTransaction(
                for: snapshot, taskCapacity: Self.taskCapacity) else { return .unchanged }
            transaction = made
        } catch USBSnapshotError.unsupportedMode, USBSnapshotError.missingTaskBoard {
            return .unchanged
        } catch {
            log("simulated display snapshot cannot be encoded reason=\(error)", .error)
            return .rejected
        }
        guard renderer.submit(downlink: transaction.payload, frameSequence: transaction.snapshotNumber) else {
            // The rendering library rejected it: the state kept by the receiver is untrustworthy, and the next one sends a full rebuild.
            chain.dropBaseline()
            return .rejected
        }
        chain.acknowledge(transaction)
        acceptedSnapshotNumber = transaction.snapshotNumber
        return .applied
    }

    // MARK: - Upstream input (called by the simulated device window)

    /// One edge of a physical key.
    public func sendKey(_ kind: ScreenPhysicalInputKind) {
        switch kind {
        case .key2Down, .key3Down: heldKeys.insert(kind)
        case .key2Up: heldKeys.remove(.key2Down)
        case .key3Up: heldKeys.remove(.key3Down)
        case .key1Down, .key1Up: break
        }
        inputSequence &+= 1
        dispatch(.physicalInput(ScreenInputEvent(
            kind: kind, sequence: inputSequence, sampleMilliseconds: uptimeMilliseconds())))
    }

    /// A click of a physical key: release edge 80 ms after the press edge.
    func tapKey(_ down: ScreenPhysicalInputKind) {
        sendKey(down)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            sendKey(down.released)
        }
    }

    /// Press edge of key 4. On the real device the device runtime derives this event from the input state report, and the host consumes it itself to switch
    /// the display source; the firmware does not react to it (wire.md "Address 1 input and Session").
    public func sendSourceSwitch() {
        dispatch(.sourceSwitchRequested(sampledMilliseconds: uptimeMilliseconds()))
    }

    /// One direction change of the joystick; return-to-center is also one change: during a dashboard the firmware moves accordingly, and diagnostics record one commit.
    public func sendJoystick(_ direction: ScreenJoystickDirection) {
        heldJoystickDirection = direction
        // Firmware action input: LEFT=1, RIGHT=2, UP=3, DOWN=4, STOP=6 (`DeviceTutorialCoordinator.inputDiagnostics`).
        lastAcceptedInput = switch direction {
        case .left: 1
        case .right: 2
        case .up: 3
        case .down: 4
        case .center: 6
        }
        acceptedInputCount &+= 1
        dispatch(.joystickDirection(ScreenJoystickChange(
            direction: direction, sampleMilliseconds: uptimeMilliseconds())))
    }

    /// Joystick click: one direction change, return-to-center after 80 ms.
    func tapJoystick(_ direction: ScreenJoystickDirection) {
        sendJoystick(direction)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            sendJoystick(.center)
        }
    }

    /// When a held input cannot receive its release (window loses focus, collapses, input is turned off): the device's keys and joystick return to released. The release edge and
    /// return-to-center are dispatched as usual by display mode — so during streaming the plugin does not keep receiving a held direction.
    public func endSustainedInput() {
        let keys = heldKeys
        let direction = heldJoystickDirection
        heldKeys = []
        heldJoystickDirection = .center
        let pressedKeys: [ScreenPhysicalInputKind] = [.key2Down, .key3Down]
        for key in pressedKeys where keys.contains(key) {
            sendKey(key.released)
        }
        if direction != .center { sendJoystick(.center) }
    }

    /// The display surface entering and leaving streaming (opening and releasing of `SimulatedDeviceDisplaySink`), the same rule as the real device switching display mode:
    /// on entering streaming a reset is sent to the plugin, and in both directions the host's input state is invalidated.
    public func displayModeChanged(enteringStreaming: Bool) {
        isStreaming = enteringStreaming
        if !enteringStreaming { releaseBoardPageJoystick() }
        guard let bindingGeneration else { return }
        let change = inputDispatch.displayModeChanged(enteringStreaming: enteringStreaming)
        if let pluginEvent = change.plugin { pluginInputHub.yield(pluginEvent) }
        inboundHub.yield(ScreenInboundObservation(
            event: change.host, bindingGeneration: bindingGeneration))
    }

    /// The joystick returns to center when the dashboard page returns to the screen: before entering streaming it may have left a held direction, and the release during streaming was handed to the plugin
    /// and never reached it.
    private func releaseBoardPageJoystick() {
        guard ownsRenderer, let renderer else { return }
        renderer.joystick(.center)
    }

    /// After the firmware receives the request it reports the input queue it has accepted; after yielding there is no endpoint to report to.
    public func requestInputDiagnostics() async throws {
        guard let bindingGeneration else { return }
        diagnosticsHub.yield(ScreenDebugInputDiagnosticsObservation(
            diagnostics: ScreenDebugInputDiagnostics(
                ready: renderer != nil, depth: 0,
                submitted: acceptedInputCount, consumed: acceptedInputCount,
                rejectedNotReady: 0, rejectedFull: 0, discardedStale: 0, resets: 0,
                lastSubmitted: lastAcceptedInput, lastConsumed: lastAcceptedInput),
            bindingGeneration: bindingGeneration))
    }

    /// Joystick direction for each arrow key: 123 left, 124 right, 125 down, 126 up.
    public nonisolated static func joystickDirection(keyCode: UInt16) -> ScreenJoystickDirection {
        switch keyCode {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        default: .center
        }
    }

    /// Take the firmware's intent from the rendering library and send it upstream: on-screen open-session, answering questions, and page turns. Called on the window's render beat.
    public func pollRenderer() {
        guard let renderer else { return }
        // The intent carries the transaction number it is based on: once the dashboard is replaced on screen, an intent based on an old transaction is stale and is not sent upstream.
        if let intent = renderer.takeIntent(), intent.snapshotSequence == acceptedSnapshotNumber {
            report(.semanticInteraction(intent))
        }
        reportNavigation()
    }

    private func reportNavigation() {
        guard let renderer else { return }
        let detail = renderer.isShowingDetail()
        let focused = renderer.focusedTaskID()
        let wasDetail = navigation.page == .detail
        let page: DisplayNavigationState.Page = detail ? .detail : .list
        if page != navigation.page || (detail && focused != navigation.detailTaskID) {
            // The list page carries no detail task or seen snapshot number.
            navigation = DisplayNavigationState(
                page: page,
                detailTaskID: detail ? focused : 0,
                viewedSnapshotNumber: detail ? acceptedSnapshotNumber ?? 0 : 0)
            report(.navigationState(navigation))
        }
        // Returning from detail to the list: switch the Mac back to the foreground app from before the session was opened, the same path as the device's back.
        if wasDetail, !detail, lastDetailTaskID != 0, let accepted = acceptedSnapshotNumber {
            report(.semanticInteraction(ScreenSemanticInteractionAction(
                kind: .returnHostSession, taskID: lastDetailTaskID, snapshotSequence: accepted)))
        }
        if detail { lastDetailTaskID = focused }
    }

    /// Device business events sent upstream (navigation, on-screen intents). When not the current device endpoint the window is read-only: input and intents are not sent upstream.
    private func report(_ event: ScreenInboundEvent) {
        guard let bindingGeneration else { return }
        inboundHub.yield(ScreenInboundObservation(event: event, bindingGeneration: bindingGeneration))
    }

    /// The device's physical input: the destination follows `DeviceInputDispatch`, the same rule as the real device's `CDCInboundChannel`.
    /// When not the current device endpoint the window is read-only: input is not sent upstream.
    private func dispatch(_ event: ScreenInboundEvent) {
        guard let bindingGeneration else { return }
        switch inputDispatch.dispatch(event, streaming: isStreaming) {
        case .host(let hostEvent):
            driveFirmware(hostEvent)
            inboundHub.yield(ScreenInboundObservation(
                event: hostEvent, bindingGeneration: bindingGeneration))
        case .plugin(let pluginEvent):
            pluginInputHub.yield(pluginEvent)
        case nil:
            break
        }
    }

    /// While the dashboard is on screen, the device's physical input goes to its own dashboard page, and the page decides what each key means. After the window collapses,
    /// the rendering library is handed back to the Settings page preview and input is no longer sent in.
    private func driveFirmware(_ event: ScreenInboundEvent) {
        guard ownsRenderer, let renderer else { return }
        switch event {
        case .physicalInput(let input): renderer.key(input.kind)
        case .joystickDirection(let change): renderer.joystick(change.direction)
        default: break
        }
    }

    private func uptimeMilliseconds() -> UInt32 {
        UInt32(ProcessInfo.processInfo.systemUptime * 1000)
    }

    // MARK: - Remaining members of the transport protocol

    /// The host presses keys on the user's behalf, using the same mapping as the real device's debug keys: up/down are joystick holds, left/right are single clicks, confirm and back are keys.
    /// The same path as the keys in the window: dispatched by the current display mode.
    public func sendInputCommand(_ input: ScreenInputEventKind) async throws {
        switch input {
        case .rotateNext: tapJoystick(.down)
        case .rotatePrevious: tapJoystick(.up)
        case .switchBoardNext: tapJoystick(.right)
        case .switchBoardPrevious: tapJoystick(.left)
        case .pressPrimary: tapKey(.key2Down)
        case .pressSecondary, .dismissSelected: tapKey(.key3Down)
        case .pushToTalkPressed, .pushToTalkReleased:
            throw SimulatedDeviceError.unsupportedInputCommand(input)
        }
    }

    /// The mirror does not consume user actions or dictation results.
    public func sendUserActionResult(_ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration) async throws {}
    public func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {}

    // MARK: - Rendering library ownership (called by the simulated device window)

    /// The simulated device window is shown and the rendering library belongs to it.
    public func takeRenderer() {
        guard !ownsRenderer else { return }
        ownsRenderer = true
        reopenMirrorSession()
    }

    /// The simulated device window collapses: reset the mirror session and hand the rendering library back to the Settings page preview.
    public func releaseRenderer() {
        guard ownsRenderer else { return }
        // After the window collapses the user's release cannot be awaited: held inputs return to released.
        endSustainedInput()
        ownsRenderer = false
        acceptedSnapshotNumber = nil
        renderer?.resetDeviceMirrorSession()
    }

    /// The coordinator's dashboard snapshot entry. Sent when the window occupies the rendering library and the simulated device is not the current device endpoint (read-only monitoring);
    /// when it is the endpoint the snapshot is published by the coordinator through `publish`, and here only the latest one is recorded for reference.
    public func bind(snapshots: AnyPublisher<DisplaySnapshot?, Never>) {
        subscriptions.removeAll()
        snapshots.sink { [weak self] snapshot in
            guard let self, let snapshot else { return }
            latest = snapshot
            if ownsRenderer, bindingGeneration == nil { _ = submit(snapshot) }
        }
        .store(in: &subscriptions)
    }

    /// Reopen the mirror session: the transaction chain restarts numbering from 1, the receiver starts from a full snapshot, and the latest dashboard is resent so the picture catches up immediately.
    private func reopenMirrorSession() {
        chain.restart()
        renderer?.beginDeviceMirrorSession()
        if let latest { _ = submit(latest) }
    }
}

private extension ScreenPhysicalInputKind {
    /// The release edge of the same key.
    var released: ScreenPhysicalInputKind {
        switch self {
        case .key1Down: .key1Up
        case .key2Down: .key2Up
        case .key3Down: .key3Up
        case .key1Up, .key2Up, .key3Up: self
        }
    }
}

