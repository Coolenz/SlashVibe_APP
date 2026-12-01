import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// External projection of the display service: the device's current display channel, the holders of the two display slots, the name screen, and the user-selected
/// display source with the candidates in the KEY4 cycle. On a real device the channel changes as the device slot's display session opens and ends; the inspection surface
/// holder can exist while the device slot is empty.
public struct DevicePluginDisplayState: Sendable, Equatable {
    public var channel: DisplayChannel?
    /// Device slot holder (the plugin shown on the device endpoint's screen); nil when there is no live session. The name screen does not count as a holder.
    public var holder: String?
    /// Inspection surface holder (the plugin previewed inside the host); nil when there is no live session.
    public var logicalHolder: String?
    /// The plugin whose name screen is currently shown on the Screen slot; nil when none.
    public var nameCard: String?
    /// The source shown on the device screen. When the endpoint's display surface reports a channel, this is the device-confirmed value, nil if unreadable; when it does not report a channel,
    /// it is the source the host decided to show (the host draws that screen itself); nil when there is no ready device endpoint.
    public var shown: DisplayOrigin?
    /// The user-selected display source; `.automatic` if KEY4 has never been pressed (first come, first served).
    public var selection: DisplaySelection
    /// Plugins in the KEY4 cycle, sorted by display name.
    public var candidates: [DisplayCandidate]
    /// Mac display state; nil = unknown.
    public var hostDisplayAsleep: Bool?

    public init(
        channel: DisplayChannel? = nil,
        holder: String? = nil,
        logicalHolder: String? = nil,
        nameCard: String? = nil,
        shown: DisplayOrigin? = nil,
        selection: DisplaySelection = .automatic,
        candidates: [DisplayCandidate] = [],
        hostDisplayAsleep: Bool? = nil
    ) {
        self.channel = channel
        self.holder = holder
        self.logicalHolder = logicalHolder
        self.nameCard = nameCard
        self.shown = shown
        self.selection = selection
        self.candidates = candidates
        self.hostDisplayAsleep = hostDisplayAsleep
    }
}

/// Read-only copy of every frame handed to the device link (for in-host preview): both pixel frames and component-tree render results pass through the same validation point.
public struct DevicePluginPreviewFrame: Sendable, Equatable {
    public let pluginID: String
    public let jpeg: Data
    public let parameters: DevicePluginDisplayParameters

    public init(pluginID: String, jpeg: Data, parameters: DevicePluginDisplayParameters) {
        self.pluginID = pluginID
        self.jpeg = jpeg
        self.parameters = parameters
    }
}

/// Display service: who gets the device's screen and input (ADR 0008 decisions 1/2), and the display source
/// the user selects with KEY4. The device has only one plugin display slot, and only the selected source's image can be sent into the slot: the holder is unique, and
/// displayStart arbitration, frame admission and input routing are all consolidated here; switching between plugins happens only here.
/// Selected-source gate: after the user has pressed KEY4, only the selected source can occupy the device slot; handoff between plugins does not rebuild
/// the device session (display mode unchanged). When the selected plugin has no on-screen display, the host shows its name screen (plugin-link-v1
/// "display source switching").
/// The switching of the device screen source has a single model (see `DisplaySourceState`): every
/// switch between the built-in source and a plugin source goes through the entering / leaving transitional states, and the device display mode is driven only by the host's activate / deactivate;
/// in transitional states, frames, PCM and input that presuppose a session are uniformly cut off or queued, leaving no path that keeps
/// routing by the old source.
/// The device service recognizes only connections, not processes: connection close, device drop and host exit all release the holder; if a plugin crashes,
/// the connection drops and the image is reclaimed automatically.
/// The source of truth for display session ownership is the two slots here; the device slot is forwarded through the displaySink port.
/// The display surface behind the device slot belongs to the currently ready device endpoint (real device or simulated device): the endpoint
/// swaps surfaces on the ready edge and states whether its display surface reports a display channel (`handleDeviceAvailable(sink:reportsDisplayChannel:)`);
/// the unavailable edge comes first, and a session is always released on the display surface that opened it. There is only one published `shown`: for endpoints whose display surface reports
/// a channel it takes the device-confirmed value, and for those that do not it takes the host's decided value. Endpoint mutual exclusion and priority are arbitrated by the availability observer
/// (ADR 0008 "device endpoint mutual exclusion" decision); simulated devices are unknown here.
/// Speaker PCM sent by the device slot holder goes to the device's speaker through the speakerSink port, starting and ending with the device slot
/// session; PCM from other plugins is dropped.
/// The holder can send pixel frames or a component tree (`displayView`): a component tree has the same admission as pixel frames,
/// how it is drawn is decided by the injected render port (native drawing in the App layer), and the drawn image is forwarded with the same validation as frames.
/// Besides the device slot, the host provides an inspection surface (preview) for the plugin previewed on the "Plugin Management" page, admitted through the same occupancy surface.
/// The inspection surface does not compete with the device slot — when the device slot is held by another plugin, the inspected object's request falls to the
/// inspection surface (non-destructive preview, ADR 0008 decision 10); frames are only validated and previewed, not sent to the device; when the device slot
/// is vacated and the device is ready, the inspection holder yields up and moves into it. After validation each frame also yields a read-only copy into
/// `previewFrames` (in-host preview), so the forwarding path is not held back by consumers.
public actor DevicePluginDisplayCoordinator {
    public struct Configuration: Sendable, Equatable {
        /// Minimum interval between two component-tree renders: rendering lays out on the main thread, and component trees arriving in the meantime keep only the latest one.
        /// The count is global to the coordinator: when the device slot and the inspection surface coexist, the combined render rate is still bound by this gate.
        public var viewRenderMinimumInterval: TimeInterval = 0.1
        /// Grace window for the former holder's in-flight frames after the host ends a session: late frames inside the window are silently dropped as stale,
        /// outside the window (or if it never held a session) they remain timing violations. Host-ended covers device drop, real-device takeover,
        /// preview switching, source switching and rejected re-authorization; a plugin yielding on its own (displayStop) is not included — it already
        /// knows the session has ended.
        public var lateFrameGrace: TimeInterval = 0.5
        /// Interval of the inspection session's device-slot reclaim probe (see "inspection surface stickiness"): while the inspection holder's frames keep
        /// flowing, the device surface is probed at this interval; 0 lets tests eliminate wall-clock waits.
        public var logicalPromotionProbeInterval: TimeInterval = 2
        /// How long to wait for the plugin to start displaying after switching to it; if there is still no image at the deadline, show the name screen.
        public var nameCardDelay: TimeInterval = 0.3
        /// Minimum time the name screen stays once shown: frames the selected plugin sends early in the meantime keep only the latest one.
        public var nameCardMinimumDuration: TimeInterval = 0.3

        public init(
            viewRenderMinimumInterval: TimeInterval = 0.1,
            lateFrameGrace: TimeInterval = 0.5,
            logicalPromotionProbeInterval: TimeInterval = 2,
            nameCardDelay: TimeInterval = 0.3,
            nameCardMinimumDuration: TimeInterval = 0.3
        ) {
            self.viewRenderMinimumInterval = viewRenderMinimumInterval
            self.lateFrameGrace = lateFrameGrace
            self.logicalPromotionProbeInterval = logicalPromotionProbeInterval
            self.nameCardDelay = nameCardDelay
            self.nameCardMinimumDuration = nameCardMinimumDuration
        }
    }

    private let linkServer: any DevicePluginLinkServerPort
    /// Display surface injected at construction: returned to when the ready edge carries no display surface (hosts and tests with only one device endpoint).
    private let defaultDeviceSink: any DevicePluginDisplaySinkPort
    /// The device slot's display surface: that of the currently ready device endpoint, replaced on the ready edge. The slot remembers the display surface it
    /// opened with, so after a surface swap existing sessions are still released on the original surface.
    private var deviceSink: any DevicePluginDisplaySinkPort
    /// Logical display surface (the inspection surface: the preview display surface the host provides to plugins); nil = this host does not provide it.
    private let logicalDisplaySink: (any DevicePluginDisplaySinkPort)?
    /// Speaker outlet: the device slot holder's PCM goes to the device from here (plugin-link-v1 "speaker channel").
    private let speakerSink: any DevicePluginSpeakerSinkPort
    private let logHandler: @Sendable (String, LogLevel) -> Void
    /// Render port for component-tree device UI (native drawing in the App layer); nil = this host does not render component trees.
    private let viewRenderer: (any DevicePluginViewRenderer)?
    /// Install directory of the holder plugin: images in the component tree resolve relative to it; if unavailable, this tree is dropped.
    private let packageRoot: @Sendable (String) async -> URL?
    /// Caption text for the name screen (host localized copy injected by the composition root).
    private let nameCardCaption: @Sendable () async -> String
    private let configuration: Configuration
    /// Sleep surface for component-tree render throttling: real clock by default; tests inject a no-op to eliminate wall-clock waits.
    private let nap: @Sendable (TimeInterval) async throws -> Void
    private var lastViewRender: ContinuousClock.Instant?
    nonisolated private let previewContinuation: AsyncStream<DevicePluginPreviewFrame>.Continuation
    /// Preview frame stream: a read-only copy from the same validation point as forwarding, latest-wins; a slow consumer only drops preview frames.
    public nonisolated let previewFrames: AsyncStream<DevicePluginPreviewFrame>

    /// Display target: the device screen (the device endpoint's slot) or the host preview (inspection surface).
    private enum DisplayTarget: Hashable, CaseIterable {
        case device
        case preview
    }

    /// Who is shown on the slot. When a plugin is drawing it is `.plugin`; when the plugin has no on-screen display the host draws the name screen,
    /// recorded as `.nameCard`. The name screen is not a plugin protocol session and produces no input or PCM.
    private enum DisplayContent: Equatable {
        case plugin(String)
        case nameCard(String)

        var pluginID: String {
            switch self {
            case .plugin(let pluginID), .nameCard(let pluginID): pluginID
            }
        }
    }

    /// A display that is already open: parameters, actual fps, outlet, and who is shown on it. A plugin holds at most
    /// one `.plugin` session (plugin-link-v1: one connection, one display session); the name screen
    /// reuses the same display but is not a protocol session.
    private struct DisplaySlot {
        let parameters: DevicePluginDisplayParameters
        let fps: Int
        let sink: any DevicePluginDisplaySinkPort
        var content: DisplayContent
    }

    /// State of the device display source: the device screen has a single origin, the built-in source or a plugin (the name screen stands for the selected
    /// plugin). The host's ownership of the device slot passes through the following states in turn; entering and leaving the stream are two
    /// transitional states, and session-dependent up/downlink signals (frames, PCM, input) are routed only between the first two stable states,
    /// and uniformly cut off or queued in transitional states. The device cannot switch sources unilaterally: the display mode is driven only by the host's activate /
    /// deactivate, and inbound changes reported by the device during transitional states are confirmations, not new intent.
    private enum DisplaySourceState: Equatable {
        /// Built-in source: the device slot is idle.
        case builtin
        /// Entering a plugin source: the device session activation (activate) is in flight. Plugin input arriving in the meantime is queued first;
        /// after the session is established, `replay` decides whether to replay it to the new holder (entering from the built-in source, starting with reset) or
        /// drop it (plugin-to-plugin handoff: those changes belong to the old session that has yielded).
        case entering(content: DisplayContent, replay: Bool)
        /// Plugin source in place: the device slot is occupied by `content`; only `.plugin` content receives input.
        case showing(DisplayContent)
        /// Leaving a plugin source: the session has ended, waiting for the device to confirm return to the built-in source. New sessions are not accepted,
        /// and invitations for the selected source are deferred until it settles.
        case leaving(content: DisplayContent?)

        var isEntering: Bool {
            if case .entering = self { return true }
            return false
        }

        var isLeaving: Bool {
            if case .leaving = self { return true }
            return false
        }
    }

    /// Grace records for sessions the host terminated unilaterally, per slot: while the terminal notice is in flight the former holder's late frames
    /// are dropped through the grace; it is voided when any new session starts on that slot.
    private struct LateSessionRecord {
        let holder: String
        let endedAt: ContinuousClock.Instant
    }

    /// Latest frame held back during the name screen dwell: when the selected plugin starts displaying early, its image waits until the dwell ends before replacing.
    private struct HeldFrame {
        let pluginID: String
        var jpeg: Data
    }

    /// Device slot: the device's screen and input belong to it; the slot is unique, and busy arbitration is here.
    private var deviceSlot: DisplaySlot?
    /// Inspection surface: the in-host preview display surface, which does not take part in device slot competition and can coexist with the device slot
    /// (one plugin on each).
    private var previewSlot: DisplaySlot?
    /// State of the device display source; the device slot, signal routing and device display mode all read this one copy.
    private var sourceState: DisplaySourceState = .builtin
    /// Sequence number of the entering window: activation is asynchronous, and two entry rounds of the same plugin (reconnect after device loss, re-invite
    /// after cancellation) are told apart by the sequence number; an old activation coming back must not claim the new window.
    private var entrySequence: UInt64 = 0
    private var activeEntry: UInt64?
    /// Restoration of the selected source deferred during a transitional state: after entering/leaving settles, re-invite according to the selection at that time.
    private var deferredRestore = false
    /// Depth count of the host driving device display mode switches (activate / deactivate in flight). During this
    /// the channel changes reported by the device are confirmations of the host's action and not treated as the device switching lanes unilaterally; the count tolerates
    /// overlapping duplicate re-authorization requests.
    private var deviceTransitionDrivers = 0
    private var isDrivingDeviceTransition: Bool { deviceTransitionDrivers > 0 }
    /// Plugin input arriving inside the entering window: the session is not yet established, so it cannot be handed to anyone. On overflow the newest is dropped,
    /// preserving the order that starts with reset; cleared entirely on leaving and on cancellation.
    private var pendingDeviceInput: [DevicePluginDisplayInputEvent] = []
    private static let pendingDeviceInputLimit = 256
    private var lateSessions: [DisplayTarget: LateSessionRecord] = [:]
    /// Time of the last inspection-surface reclaim probe: frame-driven probes are throttled by `logicalPromotionProbeInterval`.
    private var lastPromotionProbe: ContinuousClock.Instant?
    /// Preview focus plugin (the plugin selected for preview in the App): it is admitted to the inspection surface by this.
    private var previewedPluginID: String?

    /// The device's current display channel (ADR 0008). The channel is the display mode confirmed by the device and is reported only by display surfaces that report a channel
    /// (real devices): the device enters streaming when the device slot's display session opens, so having a device slot holder means having the plugin channel.
    private var displayChannel: DisplayChannel?
    /// Whether the current endpoint's display surface reports a display channel; nil = no ready device endpoint. On reporting endpoints `shown` takes
    /// the device-confirmed value, and on non-reporting ones the host's decided value — the host draws that screen itself, so the decision is the fact.
    private var endpointReportsDisplayChannel: Bool?
    /// The device is about to leave and has not become ready again (see `handleDeviceLeaving`): device sessions opened before leaving will be cut with the link,
    /// so during this period neither displayStart nor inspection promotion lands on the device surface.
    private var isDeviceLeaving = false
    /// The device endpoint is ready: the device slot accepts sessions and the inspection holder can move up.
    private var isDeviceAvailable = false

    /// The user-selected display source (KEY4 switching); `.automatic` = never selected, keeping first come, first served.
    private var selection: DisplaySelection = .automatic
    /// Plugins in the KEY4 cycle, sorted by display name; pushed by plugin orchestration.
    private var candidates: [DisplayCandidate] = []
    /// Mac display state; nil = unknown. While asleep the device slot does not accept sessions.
    private var hostDisplayAsleep: Bool?
    /// Timer task waiting for the plugin to display after switching to it.
    private var nameCardTask: Task<Void, Never>?
    /// Deadline of the name screen's minimum dwell: during it, frames sent by the selected live plugin keep only the latest one.
    private var nameCardUntil: ContinuousClock.Instant?
    /// Which plugin the dwell window belongs to. After a handoff the slot content is already `.plugin`, but the window still holds back only this plugin's frames.
    private var nameCardHolder: String?
    private var heldFrame: HeldFrame?
    private var frameFlushTask: Task<Void, Never>?

    private var stateContinuations: [UUID: AsyncStream<DevicePluginDisplayState>.Continuation] = [:]
    private var tasks: [Task<Void, Never>] = []
    private var started = false
    private var stopped = false

    public init(
        linkServer: any DevicePluginLinkServerPort,
        displaySink: any DevicePluginDisplaySinkPort,
        speakerSink: any DevicePluginSpeakerSinkPort,
        logicalDisplaySink: (any DevicePluginDisplaySinkPort)? = nil,
        viewRenderer: (any DevicePluginViewRenderer)? = nil,
        packageRoot: @escaping @Sendable (String) async -> URL? = { _ in nil },
        nameCardCaption: @escaping @Sendable () async -> String = { "" },
        configuration: Configuration = Configuration(),
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in },
        nap: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.linkServer = linkServer
        self.defaultDeviceSink = displaySink
        self.deviceSink = displaySink
        self.logicalDisplaySink = logicalDisplaySink
        self.speakerSink = speakerSink
        self.viewRenderer = viewRenderer
        self.packageRoot = packageRoot
        self.nameCardCaption = nameCardCaption
        self.configuration = configuration
        self.logHandler = logHandler
        self.nap = nap
        (previewFrames, previewContinuation) = AsyncStream.makeStream(
            of: DevicePluginPreviewFrame.self,
            bufferingPolicy: .bufferingNewest(1))
    }

    /// Creates a state subscription stream with its own buffer; a new subscriber immediately receives the current display source state.
    public func makeStateStream() -> AsyncStream<DevicePluginDisplayState> {
        let id = UUID()
        let initial = state()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeStateContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    private func removeStateContinuation(_ id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }

    private func state() -> DevicePluginDisplayState {
        let nameCard = nameCardPluginID(in: .device)
        let holder = livePluginID(in: .device)
        let logicalHolder = livePluginID(in: .preview)
        return DevicePluginDisplayState(
            channel: displayChannel,
            holder: holder,
            logicalHolder: logicalHolder,
            nameCard: nameCard,
            shown: shownSource,
            selection: selection,
            candidates: candidates,
            hostDisplayAsleep: hostDisplayAsleep)
    }

    /// The source shown on the device screen: takes the confirmed or the decided value depending on whether the endpoint's display surface reports a channel; nil when there is no endpoint.
    private var shownSource: DisplayOrigin? {
        switch endpointReportsDisplayChannel {
        case true?: return confirmedSource
        case false?: return decidedSource
        case nil: return nil
        }
    }

    /// The device-confirmed display source: computed from the channel reported by the device; nil when the channel is unknown.
    private var confirmedSource: DisplayOrigin? {
        switch displayChannel {
        case .monitor:
            return .builtin
        case .plugin:
            if let nameCard = nameCardPluginID(in: .device) { return .nameCard(nameCard) }
            if let holder = livePluginID(in: .device) { return .plugin(holder) }
            return nil
        case nil:
            return nil
        }
    }

    /// The source the host decides to show on the device screen: derived from the selected source, the name screen and the holders; nil when the selected plugin has no image yet.
    private var decidedSource: DisplayOrigin? {
        switch selection {
        case .plugin(let selected):
            if nameCardPluginID(in: .device) == selected { return .nameCard(selected) }
            if livePluginID(in: .device) == selected { return .plugin(selected) }
            return nil
        case .automatic:
            if let nameCard = nameCardPluginID(in: .device) { return .nameCard(nameCard) }
            if let holder = livePluginID(in: .device) { return .plugin(holder) }
            return .builtin
        case .builtin:
            return .builtin
        }
    }

    private func publish() {
        let state = state()
        for continuation in stateContinuations.values {
            continuation.yield(state)
        }
    }

    // MARK: - Lifecycle

    /// Start consuming the device's display surface events (once, at host startup): control messages, pixel frames, component trees,
    /// speaker PCM and connection events each subscribe to their own stream.
    public func start() async {
        guard !started else { return }
        started = true
        await consumeConnectionEvents()
        consumeControlEvents()
        consumeFrameEvents()
        consumeViewEvents()
        consumeSpeakerPCMEvents()
    }

    /// Host exit: deliver the authoritative terminal state to holders (plugin-link-v1: hostStopping) and then release sessions.
    public func stop() async {
        guard !stopped else { return }
        stopped = true
        cancelNameCardTasks()
        cancelEntry()
        deferredRestore = false
        if deviceSlot != nil {
            await releaseDeviceSlot(notice: .stopped(.hostStopping))
        }
        if previewSlot != nil {
            if let holder = livePluginID(in: .preview) {
                await linkServer.sendDisplayNotice(.stopped(.hostStopping), to: holder)
            }
            await endPreviewSession()
        }
        for task in tasks {
            task.cancel()
        }
        tasks.removeAll()
        for continuation in stateContinuations.values {
            continuation.finish()
        }
        stateContinuations.removeAll()
        previewContinuation.finish()
    }

    // MARK: - Event consumption

    private func consumeConnectionEvents() async {
        let stream = await linkServer.makeConnectionEventsStream()
        tasks.append(Task { [weak self] in
            for await event in stream {
                await self?.handleConnection(event)
            }
        })
    }

    private func consumeControlEvents() {
        let linkServer = self.linkServer
        tasks.append(Task { [weak self] in
            for await event in linkServer.controlEvents {
                await self?.handleControl(event)
            }
        })
    }

    private func consumeFrameEvents() {
        let linkServer = self.linkServer
        tasks.append(Task { [weak self] in
            for await event in linkServer.frameEvents {
                await self?.handleFrame(event)
            }
        })
    }

    private func consumeViewEvents() {
        let linkServer = self.linkServer
        tasks.append(Task { [weak self] in
            for await event in linkServer.viewEvents {
                await self?.handleView(event)
            }
        })
    }

    private func consumeSpeakerPCMEvents() {
        let linkServer = self.linkServer
        tasks.append(Task { [weak self] in
            for await event in linkServer.speakerPCMEvents {
                await self?.handleSpeakerPCM(event)
            }
        })
    }

    /// PCM from a non-device-slot holder is silently dropped (plugin-link-v1 "speaker channel"): the speaker is a
    /// best-effort stream, sending PCM is not a state transition, and it is treated differently from the timing-violation disconnect of pixel frames. The inspection surface has no device
    /// to play on, so the inspection holder's PCM is likewise not forwarded; the name screen has no protocol session.
    private func handleSpeakerPCM(_ event: DevicePluginSpeakerPCMEvent) async {
        guard !stopped, livePluginID(in: .device) == event.pluginID else { return }
        await speakerSink.submitSpeakerPCM(event.pcm)
    }

    /// Connection termination releases that plugin's session: the plugin is gone, so there is no terminal state to deliver (if a superseding new connection
    /// wants to display it must displayStart again; closing the old connection emits no event, and the session persists across connections).
    /// When the selected plugin disconnects and is still a candidate, it is replaced in place by its name screen and the device session is kept.
    private func handleConnection(_ event: DevicePluginConnectionEvent) async {
        guard !stopped, case .closed(let pluginID) = event else { return }
        guard let target = slot(of: pluginID) else { return }
        if target == .device, selectionSelects(pluginID), canHostScreenSlot, isCandidate(pluginID),
           await placeNameCard(for: pluginID, hostEnded: true, replacingLive: true) {
            logHandler("plugin.display released id=\(pluginID) reason=connectionClosed target=nameCard", .info)
            return
        }
        if target == .device {
            await releaseDeviceSlot(notice: nil)
        } else {
            await endPreviewSession()
        }
        logHandler("plugin.display released id=\(pluginID) reason=connectionClosed", .info)
        // Device slot vacated: the inspection holder moves up (when the device is not in the loop it cannot move up, and the inspection session stays in place).
        if target == .device {
            await promotePreviewSession()
        }
    }

    // MARK: - Display source selection

    /// KEY4: switch to the next source in the cycle. Does nothing when there are no candidates; the cursor is the selected plugin, or if none was selected, the
    /// plugin on screen right now; when the cursor is the last candidate it switches back to the built-in source.
    public func selectNextSource() async {
        guard !stopped, !candidates.isEmpty else { return }
        let next: DisplaySelection
        if let cursor = cycleCursorPluginID(),
           let index = candidates.firstIndex(where: { $0.pluginID == cursor }) {
            next = index + 1 < candidates.count ? .plugin(candidates[index + 1].pluginID) : .builtin
        } else {
            next = .plugin(candidates[0].pluginID)
        }
        await applySelection(next)
    }

    private func cycleCursorPluginID() -> String? {
        switch selection {
        case .plugin(let id): return id
        case .builtin: return nil
        case .automatic: return livePluginID(in: .device)
        }
    }

    /// Plugin orchestration pushes the candidates (enabled plugins that can take over the device screen, sorted by display name). When the selected plugin leaves the candidates it falls back to the built-in source.
    public func updateCandidates(_ list: [DisplayCandidate]) async {
        guard !stopped, list != candidates else { return }
        candidates = list
        if case .plugin(let id) = selection, !list.contains(where: { $0.pluginID == id }) {
            await applySelection(.builtin)
            return
        }
        publish()
    }

    /// Mac display state; while asleep the device slot does not accept sessions, and the live image goes dark together with the built-in source.
    public func setHostDisplayPower(_ state: HostDisplayPowerState?) async {
        guard !stopped else { return }
        let asleep = state.map { $0 == .asleep }
        guard hostDisplayAsleep != asleep else { return }
        hostDisplayAsleep = asleep
        switch asleep {
        case true?:
            cancelNameCardTasks()
            if deviceSlot != nil {
                await releaseDeviceSlot(notice: .stopped(.deviceUnavailable))
            } else {
                // Entering in flight: after activation returns it will give up because the screen-off removed its precondition; void the window here first.
                cancelEntry()
                publish()
            }
            logHandler("plugin.display screen slot released reason=hostAsleep", .info)
        case false?:
            publish()
            await restoreSelection()
            logHandler("plugin.display selected source restored reason=hostAwake", .info)
        case nil:
            publish()
        }
    }

    private func applySelection(_ next: DisplaySelection) async {
        guard !stopped else { return }
        cancelNameCardTasks()
        selection = next
        switch next {
        case .automatic:
            publish()
        case .builtin:
            if deviceSlot != nil {
                await releaseDeviceSlot(notice: .stopped(.switched))
            } else {
                publish()
            }
        case .plugin(let id):
            publish()
            await invite(id)
        }
    }

    /// Invite the selected plugin to display, and start the name screen's wait. If it occupies the inspection surface, first have the inspection session yield
    /// (`relinquishInspectionSession`). Plugins are not disturbed during transitional states: after entering/leaving settles, restoration is
    /// done uniformly per the selection at that time (runDeferredRestore), to avoid bouncing the request back as busy.
    private func invite(_ pluginID: String) async {
        guard !stopped, canHostScreenSlot else { return }
        if sourceState.isEntering || sourceState.isLeaving {
            deferredRestore = true
            return
        }
        if livePluginID(in: .device) == pluginID {
            return
        }
        await relinquishInspectionSession(of: pluginID)
        await linkServer.sendDisplayAvailable(to: pluginID)
        if nameCardPluginID(in: .device) != pluginID {
            scheduleNameCard(for: pluginID)
        }
    }

    /// Before the inspection holder yields to the Screen slot, first terminate its inspection session and deliver the terminal state. The inspection session is sticky
    /// — a plugin does not respond to displayAvailable while a session is active and re-requests only after receiving the terminal state; sending only the invitation
    /// cannot move it (plugin-link-v1 "display source switching"). After the terminal state the caller sends displayAvailable.
    private func relinquishInspectionSession(of pluginID: String) async {
        guard livePluginID(in: .preview) == pluginID else { return }
        await endPreviewSession()
        await linkServer.sendDisplayNotice(.stopped(.deviceUnavailable), to: pluginID)
    }

    /// Whether the Screen slot can accept a display session right now: requires the device endpoint ready, not leaving, and the Mac not screen-off.
    private var canHostScreenSlot: Bool {
        isDeviceAvailable && !isDeviceLeaving && hostDisplayAsleep != true
    }

    /// Restore the display invitation per the selected source. In transitional states only note "restore after settling", executed when the state machine closes out;
    /// do not invite directly, to avoid a new session colliding with an old cutover that has not finished.
    private func restoreSelection() async {
        guard !sourceState.isEntering, !sourceState.isLeaving else {
            deferredRestore = true
            return
        }
        deferredRestore = false
        switch selection {
        case .automatic:
            await promotePreviewSession()
        case .builtin:
            break
        case .plugin(let id):
            await invite(id)
        }
    }

    private func selectionSelects(_ pluginID: String) -> Bool {
        if case .plugin(let selected) = selection { return selected == pluginID }
        return false
    }

    private func selectionBlocks(_ pluginID: String) -> Bool {
        switch selection {
        case .automatic: return false
        case .builtin: return true
        case .plugin(let selected): return selected != pluginID
        }
    }

    private func isCandidate(_ pluginID: String) -> Bool {
        candidates.contains { $0.pluginID == pluginID }
    }

    // MARK: - Name screen

    private func scheduleNameCard(for pluginID: String) {
        nameCardTask?.cancel()
        let delay = configuration.nameCardDelay
        nameCardTask = Task { [weak self] in
            guard let self else { return }
            if delay > 0 { try? await self.nap(delay) }
            guard !Task.isCancelled else { return }
            await self.showNameCardIfStillSelected(pluginID)
        }
    }

    private func showNameCardIfStillSelected(_ pluginID: String) async {
        guard !stopped, selectionSelects(pluginID), canHostScreenSlot else { return }
        if livePluginID(in: .device) == pluginID {
            return
        }
        // The plugin is still displaying on the inspection surface: it has an image, so the name screen does not conclude "no device image". Moving the
        // session belongs to the invitation and the throttled probe of inspection promotion (promotePreviewSession); once the name screen occupies the
        // device slot, the probe is blocked.
        if livePluginID(in: .preview) == pluginID {
            return
        }
        await placeNameCard(for: pluginID, hostEnded: true)
    }

    /// Put the plugin's name screen on the Screen slot: reuse the already-open display (open it first if the slot is empty);
    /// when the old occupant is a live session, the replacement outlet delivers the terminal state. Returns false on render failure, leaving the screen as it was.
    /// `replacingLive` = the caller intends to replace its own live session (voluntary yield, disconnect);
    /// otherwise, if a live image from the same plugin appears during rendering it has already gone on screen, and the name screen yields; a live image from another
    /// plugin is exactly what the name screen is meant to replace.
    @discardableResult
    private func placeNameCard(
        for pluginID: String,
        hostEnded: Bool,
        reason: DevicePluginDisplayStoppedReason = .switched,
        replacingLive: Bool = false
    ) async -> Bool {
        var sink: any DevicePluginDisplaySinkPort
        var parameters: DevicePluginDisplayParameters
        var fps: Int
        var entrySequence: UInt64?
        if let existing = deviceSlot {
            sink = existing.sink
            parameters = existing.parameters
            fps = existing.fps
        } else {
            // The name screen also needs the device surface opened (the device enters streaming), which is likewise an entry round: during this there is no
            // protocol session, and input is neither forwarded to anyone nor replayed.
            guard sourceState == .builtin else {
                logHandler("plugin.display nameCard deferred id=\(pluginID) reason=sourceTransition", .debug)
                return false
            }
            // The endpoint may change while activation is in flight: the later release and image both land on the display surface of this activation.
            sink = deviceSink
            let sequence = beginEntry(.nameCard(pluginID), replay: false)
            guard case .active(let actualFps, let reported) = await activateDeviceSurface(
                sink, fps: DevicePluginDisplayParameters.defaultFps) else {
                cancelEntry()
                logHandler("plugin.display nameCard unavailable id=\(pluginID)", .warning)
                return false
            }
            parameters = reported
            fps = actualFps
            guard selectionSelects(pluginID), canHostScreenSlot, deviceSlot == nil,
                  isActiveEntry(sequence) else {
                // During activation the plugin may have gone on screen itself or the selected source may have changed: yield, and do not release someone else's session.
                await abandonNameCardEntry(sequence, sink: sink)
                return false
            }
            entrySequence = sequence
        }
        guard let jpeg = await renderNameCard(for: pluginID, parameters: parameters) else {
            logHandler("plugin.display nameCard render failed id=\(pluginID)", .error)
            if let entrySequence {
                await abandonNameCardEntry(entrySequence, sink: sink)
            }
            return false
        }
        // During rendering the session may have changed hands: if the same plugin already has a live image, do not put the name screen (except when the caller explicitly
        // intends to replace); another plugin's live image is taken over normally by the replacement outlet.
        guard selectionSelects(pluginID), canHostScreenSlot,
              replacingLive || livePluginID(in: .device) != pluginID else {
            if let entrySequence {
                await abandonNameCardEntry(entrySequence, sink: sink)
            }
            return false
        }
        let shownAt = ContinuousClock().now
        let card = DisplaySlot(parameters: parameters, fps: fps, sink: sink,
                               content: .nameCard(pluginID))
        await transferScreenSlot(to: card, reason: reason, hostEnded: hostEnded)
        previewContinuation.yield(DevicePluginPreviewFrame(
            pluginID: pluginID, jpeg: jpeg, parameters: parameters))
        await sink.submitFrame(jpeg: jpeg, from: pluginID)
        let until = shownAt.advanced(by: .seconds(configuration.nameCardMinimumDuration))
        nameCardUntil = until
        nameCardHolder = pluginID
        scheduleFrameFlush(for: until)
        if let entrySequence {
            await completeEntry(entrySequence, content: .nameCard(pluginID), replayTo: nil)
        }
        logHandler("plugin.display nameCard id=\(pluginID)", .info)
        return true
    }

    /// Full-screen image of the name screen: reuses the component-tree render port to draw a tree containing only the name and the caption.
    private func renderNameCard(
        for pluginID: String, parameters: DevicePluginDisplayParameters
    ) async -> Data? {
        guard let viewRenderer, let packageRoot = await packageRoot(pluginID) else { return nil }
        let displayName = candidates.first { $0.pluginID == pluginID }?.displayName ?? pluginID
        var children: [DevicePluginView] = [.text(displayName, style: .title, tone: .normal)]
        let caption = await nameCardCaption()
        if !caption.isEmpty {
            children.append(.text(caption, style: .caption, tone: .normal))
        }
        let view = DevicePluginView.stack(axis: .vertical, spacing: 12, children: children)
        return await viewRenderer.renderFrame(view, packageRoot: packageRoot, parameters: parameters)
    }

    /// During the name screen dwell, frames sent early by the selected plugin keep only the latest one; at the deadline they are sent to the device and preview.
    private func holdFrameIfResident(pluginID: String, jpeg: Data) -> Bool {
        guard let until = nameCardUntil, ContinuousClock().now < until,
              nameCardHolder == pluginID else { return false }
        heldFrame = HeldFrame(pluginID: pluginID, jpeg: jpeg)
        return true
    }

    private func scheduleFrameFlush(for until: ContinuousClock.Instant) {
        frameFlushTask?.cancel()
        let seconds = ContinuousClock().now.duration(to: until) / .seconds(1)
        guard seconds > 0 else {
            heldFrame = nil
            nameCardUntil = nil
            nameCardHolder = nil
            return
        }
        frameFlushTask = Task { [weak self] in
            guard let self else { return }
            try? await self.nap(seconds)
            guard !Task.isCancelled else { return }
            await self.flushHeldFrame()
        }
    }

    private func flushHeldFrame() async {
        frameFlushTask = nil
        nameCardUntil = nil
        nameCardHolder = nil
        guard let held = heldFrame else { return }
        heldFrame = nil
        guard let display = display(of: held.pluginID) else { return }
        previewContinuation.yield(DevicePluginPreviewFrame(
            pluginID: held.pluginID, jpeg: held.jpeg, parameters: display.parameters))
        await display.sink.submitFrame(jpeg: held.jpeg, from: held.pluginID)
    }

    private func cancelNameCardTasks() {
        nameCardTask?.cancel()
        nameCardTask = nil
        frameFlushTask?.cancel()
        frameFlushTask = nil
        heldFrame = nil
        nameCardUntil = nil
        nameCardHolder = nil
    }

    // MARK: - Display surface

    private func handleControl(_ event: DevicePluginControlEvent) async {
        guard !stopped else { return }
        switch event {
        case .displayStartRequested(let id, let fps):
            await handleDisplayStart(pluginID: id, fps: fps)
        case .displayStopRequested(let id):
            await handleDisplayStop(pluginID: id)
        }
    }

    private func handleDisplayStart(pluginID: String, fps: Int?) async {
        if let fps, !DevicePluginDisplayParameters.fpsClosedSet.contains(fps) {
            logHandler("plugin.display violation id=\(pluginID) reason=fps \(fps) outside closed set", .warning)
            await linkServer.closeForProtocolViolation(pluginID: pluginID, message: "fps must be one of 15/30/45/60")
            return
        }
        let requestedFps = fps ?? DevicePluginDisplayParameters.defaultFps

        // The user selected another source: the requester does not take the device slot and can only fall to the inspection surface.
        if selectionBlocks(pluginID) {
            if livePluginID(in: .device) == pluginID {
                // Re-authorization collides with a source switch: the original session is terminated together with the rejection (plugin-link-v1 "activation and lifecycle").
                await releaseDeviceSlot(notice: nil)
            }
            if await beginPreviewSessionIfAdmitted(
                pluginID, requestedFps: requestedFps, requestedFpsForLog: fps) {
                return
            }
            logHandler("plugin.display denied id=\(pluginID) reason=busy holder=\(screenHolderDescription)", .warning)
            await linkServer.sendDisplayNotice(.startDenied(.busy), to: pluginID)
            return
        }

        // While the Mac screen is off the device slot opens no session and does not touch the device.
        if hostDisplayAsleep == true {
            logHandler("plugin.display denied id=\(pluginID) reason=hostAsleep", .warning)
            await linkServer.sendDisplayNotice(.startDenied(.deviceUnavailable), to: pluginID)
            return
        }

        // The device is returning to the built-in source: no new session now; re-invite per the selected source after it settles.
        if sourceState.isLeaving {
            deferredRestore = true
            logHandler("plugin.display denied id=\(pluginID) reason=sourceLeaving", .warning)
            await linkServer.sendDisplayNotice(.startDenied(.deviceUnavailable), to: pluginID)
            return
        }
        // Entering window: duplicate requests from the same plugin are answered uniformly by the in-flight activation; when the name screen blocks the selected plugin's
        // own request, re-invite after it settles; other plugins are temporarily busy.
        if case .entering(let content, _) = sourceState {
            if content.pluginID != pluginID {
                if await beginPreviewSessionIfAdmitted(
                    pluginID, requestedFps: requestedFps, requestedFpsForLog: fps) {
                    return
                }
                logHandler("plugin.display denied id=\(pluginID) reason=busy holder=\(content.pluginID)", .warning)
                await linkServer.sendDisplayNotice(.startDenied(.busy), to: pluginID)
            } else if case .nameCard = content {
                deferredRestore = true
                await linkServer.sendDisplayNotice(.startDenied(.busy), to: pluginID)
            } else {
                logHandler("plugin.display start ignored id=\(pluginID) reason=entryInFlight", .debug)
            }
            return
        }

        // The selected source takes over the device slot: handoff, the device session is kept, and the display mode is not switched. The name screen's
        // minimum dwell window is not cleared: after the handoff its frames are still held back first and sent at the deadline.
        if selectionSelects(pluginID), let current = deviceSlot,
           current.content != .plugin(pluginID) {
            nameCardTask?.cancel()
            nameCardTask = nil
            await handOverScreenSlot(to: pluginID, fps: fps)
            return
        }

        // Re-authorization: the holder is unchanged, the session was never interrupted; refresh parameters from the current device facts.
        if livePluginID(in: .device) == pluginID {
            if isDeviceLeaving {
                await handleDisplayStartWithoutDevice(
                    pluginID: pluginID, requestedFps: requestedFps, requestedFpsForLog: fps)
                return
            }
            let sink = deviceSink
            switch await activateDeviceSurface(sink, fps: requestedFps) {
            case .active(let actualFps, let parameters):
                // During activation the session may have been terminated concurrently (device drop, source switch, surface change): the old session is no longer
                // re-authorized. When the device surface now belongs to a new entry/handoff it must not be touched.
                guard case .showing(.plugin(pluginID)) = sourceState else {
                    if sourceState == .builtin {
                        await deactivateDeviceSurface(sink)
                    }
                    await linkServer.sendDisplayNotice(
                        .startDenied(selectionBlocks(pluginID) ? .busy : .deviceUnavailable),
                        to: pluginID)
                    return
                }
                await beginSession(
                    .device,
                    holder: pluginID,
                    parameters: parameters,
                    fps: actualFps,
                    requestedFps: fps,
                    sink: sink)
            case .deviceUnavailable:
                await handleDisplayStartWithoutDevice(
                    pluginID: pluginID, requestedFps: requestedFps, requestedFpsForLog: fps)
            }
            return
        }

        // Entering a plugin source from the built-in source: first set up the entering window (input is queued during it), and build the session after the device confirms entering streaming.
        if sourceState == .builtin {
            if isDeviceLeaving {
                await handleDisplayStartWithoutDevice(
                    pluginID: pluginID, requestedFps: requestedFps, requestedFpsForLog: fps)
                return
            }
            // The endpoint may change while activation is in flight: the later release and session building both land on the display surface of this activation.
            let sink = deviceSink
            let sequence = beginEntry(.plugin(pluginID), replay: true)
            switch await activateDeviceSurface(sink, fps: requestedFps) {
            case .active(let actualFps, let parameters):
                guard isActiveEntry(sequence) else {
                    // This entry round has been cancelled (device lost, leaving, host exit). When no newer entry
                    // takes over, release the device surface just activated; when a newer entry exists the surface belongs to it and must not be touched.
                    if sourceState == .builtin {
                        await deactivateDeviceSurface(sink)
                    }
                    return
                }
                // During activation the selected source may have changed or the Mac may have gone screen-off: without the precondition no session is established.
                guard entryAdmissionHolds, !selectionBlocks(pluginID) else {
                    await abandonEntry(
                        sequence,
                        pluginID: pluginID,
                        sink: sink,
                        reason: entryAdmissionHolds ? .busy : .deviceUnavailable)
                    return
                }
                await beginSession(
                    .device,
                    holder: pluginID,
                    parameters: parameters,
                    fps: actualFps,
                    requestedFps: fps,
                    sink: sink,
                    entrySequence: sequence)
            case .deviceUnavailable:
                guard isActiveEntry(sequence) else { return }
                cancelEntry()
                await handleDisplayStartWithoutDevice(
                    pluginID: pluginID, requestedFps: requestedFps, requestedFpsForLog: fps)
            }
            return
        }
        if await beginPreviewSessionIfAdmitted(
            pluginID, requestedFps: requestedFps, requestedFpsForLog: fps) {
            return
        }
        logHandler("plugin.display denied id=\(pluginID) reason=busy holder=\(screenHolderDescription)", .warning)
        await linkServer.sendDisplayNotice(.startDenied(.busy), to: pluginID)
    }

    /// Where displayStart goes when the device surface is unavailable: an inspectable plugin continues on the inspection surface. The holder is unchanged, so no gap —
    /// establish the new session first and then release the old slot, with in-flight frames routed to the new slot in between; deactivate is idempotent on a non-activated state.
    private func handleDisplayStartWithoutDevice(
        pluginID: String, requestedFps: Int, requestedFpsForLog: Int?
    ) async {
        if await beginPreviewSessionIfAdmitted(pluginID, requestedFps: requestedFps, requestedFpsForLog: requestedFpsForLog) {
            return
        }
        // Re-authorization collides with device unavailability: the session loses device backing and is terminated together with the rejection.
        if livePluginID(in: .device) == pluginID {
            await releaseDeviceSlot(notice: nil)
        }
        logHandler("plugin.display denied id=\(pluginID) reason=deviceUnavailable", .warning)
        await linkServer.sendDisplayNotice(.startDenied(.deviceUnavailable), to: pluginID)
    }

    /// displayStart within inspection-surface admission: when the inspection slot is idle, activate the logical surface and establish the session. When the inspection slot is held by another
    /// plugin, reject as busy (slot is unique, first come, first served). Returns false when no inspection surface is provided or not within admission,
    /// leaving the caller to finish with device slot semantics; returns true when rejected or authorized under inspection-surface semantics.
    private func beginPreviewSessionIfAdmitted(
        _ pluginID: String, requestedFps: Int, requestedFpsForLog: Int?
    ) async -> Bool {
        guard let logicalDisplaySink, allowsPreview(pluginID) else { return false }
        if let held = previewSlot, held.content.pluginID != pluginID {
            logHandler("plugin.display denied id=\(pluginID) reason=busy holder=\(held.content.pluginID) surface=preview", .warning)
            await linkServer.sendDisplayNotice(.startDenied(.busy), to: pluginID)
            return true
        }
        guard case .active(let actualFps, let parameters) = await logicalDisplaySink.activate(fps: requestedFps) else {
            logHandler("plugin.display denied id=\(pluginID) reason=deviceUnavailable surface=preview", .warning)
            await linkServer.sendDisplayNotice(.startDenied(.deviceUnavailable), to: pluginID)
            return true
        }
        await beginSession(
            .preview,
            holder: pluginID,
            parameters: parameters,
            fps: actualFps,
            requestedFps: requestedFpsForLog,
            sink: logicalDisplaySink)
        return true
    }

    /// The single exit for slot session establishment: record ownership, void the slot's late-frame grace record (the new session counts from now),
    /// publish state, and deliver started to the holder; on the inspection surface the log carries a surface annotation.
    /// A plugin holds at most one session: its old session on the other slot disappears together with the new one (surface-change rebuild)
    /// — the new slot is set up first and then the old slot's outlet is released, with in-flight frames routed to the new slot in between; deactivate is idempotent on a
    /// non-activated state.
    /// A device slot session counts as established only once started has been delivered: the entering window settles only after it and the queued input have finished
    /// replaying (`entrySequence`); re-authorization does not touch the display source state, and the session was never interrupted.
    private func beginSession(
        _ slot: DisplayTarget,
        holder: String,
        parameters: DevicePluginDisplayParameters,
        fps: Int,
        requestedFps: Int?,
        sink: any DevicePluginDisplaySinkPort,
        entrySequence: UInt64? = nil
    ) async {
        let other: DisplayTarget = slot == .device ? .preview : .device
        var released: (any DevicePluginDisplaySinkPort)?
        var releasedDevice = false
        if let previous = display(in: other), previous.content.pluginID == holder {
            setDisplay(nil, in: other)
            lateSessions[other] = nil
            released = previous.sink
            // What is yielded is the device slot: the device session ends with it. The new slot is set up first and then the old slot is released, with
            // in-flight frames routed to the new slot in between; the confirmation that the device surface returned to the built-in source must be awaited, and the display source stays leaving.
            if other == .device {
                releasedDevice = true
                activeEntry = nil
                pendingDeviceInput.removeAll()
                sourceState = .leaving(content: previous.content)
            }
        }
        setDisplay(DisplaySlot(
            parameters: parameters, fps: fps, sink: sink,
            content: .plugin(holder)), in: slot)
        lateSessions[slot] = nil
        if slot == .device, entrySequence == nil {
            // Re-authorization: the session was not interrupted, and what is on the device is still this plugin.
            sourceState = .showing(.plugin(holder))
        }
        publish()
        if let released {
            if releasedDevice {
                await speakerSink.stopSpeaker()
                await deactivateDeviceSurface(released)
                if sourceState.isLeaving {
                    sourceState = .builtin
                    publish()
                    await runDeferredRestore()
                }
            } else {
                await released.deactivate()
            }
        }
        await linkServer.sendDisplayNotice(.started(parameters: parameters, fps: fps), to: holder)
        if slot == .device, let entrySequence {
            await completeEntry(entrySequence, content: .plugin(holder), replayTo: holder)
        }
        let surfaceTag = slot == .preview ? " surface=preview" : ""
        logHandler("plugin.display started id=\(holder) requested=\(String(describing: requestedFps)) actual=\(fps)\(surfaceTag)", .info)
    }

    /// The Screen slot changes hands while the device session is kept: when the user switches source only the holder changes, and the device does not switch display mode.
    /// In the handoff window the old holder has yielded and the new holder's session counts as established only once started is delivered; input arriving in the
    /// meantime is handed to no one.
    private func handOverScreenSlot(to pluginID: String, fps: Int?) async {
        guard let current = deviceSlot else { return }
        // The handoff starts the moment the source switch request is received: the old holder yields, and input within the window is handed to no one.
        let sequence = beginEntry(.plugin(pluginID), replay: false)
        // The new holder was originally on the inspection surface: its session merges into the device slot with the handoff, since a plugin holds at most one session.
        if let inspected = previewSlot, inspected.content.pluginID == pluginID {
            await endPreviewSession()
        }
        // During the end of the inspection session the device may drop and the old session may be terminated concurrently: if the precondition is gone, abandon the handoff.
        guard let latest = deviceSlot,
              latest.content.pluginID == current.content.pluginID,
              isActiveEntry(sequence) else { return }
        let actualFps = fps ?? latest.fps
        let next = DisplaySlot(parameters: latest.parameters, fps: actualFps,
                               sink: latest.sink, content: .plugin(pluginID))
        await transferScreenSlot(to: next)
        await linkServer.sendDisplayNotice(.started(parameters: latest.parameters, fps: actualFps), to: pluginID)
        await completeEntry(sequence, content: .plugin(pluginID), replayTo: nil)
        logHandler("plugin.display started id=\(pluginID) requested=\(String(describing: fps)) actual=\(actualFps) surface=handover", .info)
    }

    /// Replacement of the device slot occupant: the device session is kept and only the slot content changes (name screen replaces live image,
    /// or handoff to another plugin). When the old occupant is a live session it receives the terminal state; the name screen has no protocol session
    /// and sends no notification. Returning to the built-in source does not go through here but uniformly through releaseDeviceSlot (input, frames, PCM cut over together).
    private func transferScreenSlot(
        to next: DisplaySlot,
        reason: DevicePluginDisplayStoppedReason = .switched,
        hostEnded: Bool = true
    ) async {
        let previous = deviceSlot
        let previousHolder: String? = previous.flatMap {
            if case .plugin(let pluginID) = $0.content { pluginID } else { nil }
        }
        if let previousHolder, hostEnded {
            lateSessions[.device] = LateSessionRecord(
                holder: previousHolder, endedAt: ContinuousClock().now)
        } else {
            lateSessions[.device] = nil
        }
        deviceSlot = next
        if case .showing = sourceState {
            // The content is replaced within the same device session: the display source is the slot content. The caller closes out the handoff window
            // after started is delivered; not touched here.
            sourceState = .showing(next.content)
        }
        publish()
        if let previousHolder {
            await linkServer.sendDisplayNotice(.stopped(reason), to: previousHolder)
            await speakerSink.stopSpeaker()
        }
    }

    /// Inspection surface admission: the preview focus plugin of the plugin management page.
    private func allowsPreview(_ pluginID: String) -> Bool {
        previewedPluginID == pluginID
    }

    private func handleDisplayStop(pluginID: String) async {
        guard let slot = slot(of: pluginID) else {
            logHandler("plugin.display violation id=\(pluginID) reason=displayStop without an active session", .warning)
            await linkServer.closeForProtocolViolation(pluginID: pluginID, message: "displayStop without an active display session")
            return
        }
        // The selected plugin yields voluntarily and is still a candidate: replace it in place with its name screen and keep the device session.
        if slot == .device, selectionSelects(pluginID), canHostScreenSlot, isCandidate(pluginID) {
            if await placeNameCard(
                for: pluginID, hostEnded: false, reason: .pluginRequested, replacingLive: true) {
                logHandler("plugin.display stopped id=\(pluginID) reason=pluginRequested surface=nameCard", .info)
            } else {
                await releaseDeviceSlot(hostEnded: false, notice: .stopped(.pluginRequested))
                logHandler("plugin.display stopped id=\(pluginID) reason=pluginRequested", .info)
            }
            return
        }
        if slot == .device {
            await releaseDeviceSlot(hostEnded: false, notice: .stopped(.pluginRequested))
        } else {
            await endPreviewSession(hostEnded: false)
            await linkServer.sendDisplayNotice(.stopped(.pluginRequested), to: pluginID)
        }
        logHandler("plugin.display stopped id=\(pluginID) reason=pluginRequested", .info)
        // A plugin yielding on its own does not trigger the inspection holder moving up: the yielder may re-request right away, and moving up to take the slot would
        // break its recovery cadence into busy.
    }

    /// Device drop (disconnect/maintenance): terminate the device slot session and deliver the authoritative terminal state to the holder
    /// (plugin-link-v1 "activation and lifecycle" deviceUnavailable). Channel awareness is voided
    /// together with the device loss — the first edge is re-established after reconnect. The inspection surface is the host's internal display surface and does not end with
    /// device loss — the image being previewed continues. A former holder that can move onto the inspection surface after the drop does not wait for retry backoff:
    /// displayAvailable is delivered right away, and a new displayStart lands on the inspection surface.
    public func handleDeviceUnavailable() async {
        guard !stopped else { return }
        isDeviceAvailable = false
        cancelNameCardTasks()
        await releaseDeviceSession()
    }

    /// Called before the device leaves: when the display runtime is deactivated the device link closes with it; logout deactivation goes through here (plugins keep running).
    /// Session release hands the image back to the dashboard via the device link, so it must be delivered before the link closes — if released after the link drops,
    /// the device stays on the streaming image. The terminal state is the same as for a drop (deviceUnavailable); afterwards, until the device is ready again,
    /// the device surface does not accept sessions.
    public func handleDeviceLeaving() async {
        guard !stopped else { return }
        isDeviceLeaving = true
        isDeviceAvailable = false
        cancelNameCardTasks()
        await releaseDeviceSession()
    }

    /// The single exit for the device slot session ending as the device leaves. The channel is voided after session release: release switches the device
    /// back to the dashboard, and the device runtime then sends the built-in channel, so voiding later avoids leaving a channel for a device that is gone.
    /// Cancel directly when entering is in flight: the device is already gone, and this entry round no longer establishes a session.
    private func releaseDeviceSession() async {
        cancelEntry()
        if let content = await releaseDeviceSlot(notice: .stopped(.deviceUnavailable)) {
            if case .plugin(let holder) = content {
                logHandler("plugin.display stopped id=\(holder) reason=deviceUnavailable", .warning)
                if allowsPreview(holder) {
                    await linkServer.sendDisplayAvailable(to: holder)
                }
            } else {
                logHandler("plugin.display nameCard released id=\(content.pluginID) reason=deviceUnavailable", .info)
            }
        }
        // The endpoint is no longer ready: the channel and the endpoint's reporting capability are voided together, and `shown` returns to unknown.
        let hadEndpointFacts = displayChannel != nil || endpointReportsDisplayChannel != nil
        displayChannel = nil
        endpointReportsDisplayChannel = nil
        if hadEndpointFacts {
            publish()
        }
    }

    /// The device endpoint returns to ready: if the selected source is a plugin, re-invite it to display; if none was ever selected, let the inspection holder move up.
    /// Does nothing when the device slot is already held by another plugin.
    /// `sink` is this endpoint's display surface, and device sessions opened afterwards all go through it; if omitted, returns to the display surface
    /// injected at construction. It must arrive after the unavailable edge: existing sessions were already released on the unavailable edge, on the display surfaces
    /// that opened them.
    /// `reportsDisplayChannel` says whether this endpoint's display surface reports a display channel: `shown` takes
    /// the device-confirmed value on reporting endpoints and the host's decided value on non-reporting ones.
    public func handleDeviceAvailable(
        sink: (any DevicePluginDisplaySinkPort)? = nil,
        reportsDisplayChannel: Bool = true
    ) async {
        guard !stopped else { return }
        isDeviceLeaving = false
        isDeviceAvailable = true
        deviceSink = sink ?? defaultDeviceSink
        if endpointReportsDisplayChannel != reportsDisplayChannel {
            endpointReportsDisplayChannel = reportsDisplayChannel
            publish()
        }
        await restoreSelection()
    }

    /// The selected source returns to unselected (first come, first served). Called by the availability observer before the ready edge when the device endpoint changes:
    /// a selection made on one endpoint does not belong to another endpoint.
    public func resetSelection() async {
        guard !stopped, selection != .automatic else { return }
        selection = .automatic
        publish()
    }

    /// When the device slot is vacated and the device endpoint is ready, the inspection holder moves up: probe means takeover — if the device surface is available it is not
    /// released; the inspection session is terminated directly with the terminal state and displayAvailable delivered, and the plugin's new displayStart
    /// activate reopens a session on the device surface (the sink releases by itself on a duplicate activate). Probing and
    /// moving up are merged, producing no "open once and close once" screen disturbance; when the device is unavailable (probe fails)
    /// nothing is done: the inspection session stays in place, avoiding back-and-forth between the terminal state and re-requests.
    /// Trigger surfaces: holder connection close, device ready edge, and throttled probes driven by the inspection holder's frame flow
    /// (see "inspection surface stickiness"). No probing when the device endpoint is not ready (never connected, left ready, before leaving):
    /// during this time the device surface belongs to no endpoint, and a probe would hit a link with no session.
    /// After the user has selected a source, only the selected plugin moves up (when none is selected the existing behavior holds).
    private func promotePreviewSession() async {
        guard !stopped, isDeviceAvailable, !isDeviceLeaving, deviceSlot == nil,
              sourceState == .builtin, hostDisplayAsleep != true, let preview = previewSlot,
              case .plugin(let holder) = preview.content,
              selection == .automatic || selectionSelects(holder) else { return }
        // The endpoint may change while the probe is in flight: when the probe session is orphaned, what is released is the display surface of this activation.
        let sink = deviceSink
        guard case .active = await activateDeviceSurface(sink, fps: preview.fps) else { return }
        // While waiting for the probe to return (actor reentrancy) the precondition may have become invalid: when the device slot is taken by a concurrent request,
        // the device surface belongs to the new session, and the probe activation has been absorbed by its re-authorization and must not be released; when the inspection holder
        // is replaced, the probe session is orphaned, and after releasing it this move-up is abandoned.
        guard deviceSlot == nil, sourceState == .builtin else { return }
        guard livePluginID(in: .preview) == holder else {
            await deactivateDeviceSurface(sink)
            return
        }
        await relinquishInspectionSession(of: holder)
        await linkServer.sendDisplayAvailable(to: holder)
        logHandler("plugin.display stopped id=\(holder) reason=deviceReady surface=preview", .info)
    }

    /// Inspection surface stickiness: the plugin SDK does not retry while a session is active, so once an inspection session forms it does not return
    /// to the device slot by itself — especially when the first authorization hits a transient device-surface failure (the readiness window during host startup, re-authorization
    /// hitting a drop) while the management page happens to be open, and such failures produce no ready edge. The inspection holder's
    /// continuous frame flow is a live signal of "being inspected": when the device endpoint is ready and the device slot is idle, probe to move up on a throttle,
    /// relying on no edge.
    private func promotePreviewSessionIfDue() async {
        let now = ContinuousClock().now
        if let lastPromotionProbe,
           lastPromotionProbe.duration(to: now) / .seconds(1) < configuration.logicalPromotionProbeInterval {
            return
        }
        lastPromotionProbe = now
        await promotePreviewSession()
    }

    /// Display channel edge entry (fed in by the composition root after consuming IPC `displayChannelStates`): only records what the device is currently
    /// showing and takes no part in occupancy arbitration; a repeated identical channel does not change state. The plugin channel on a real device comes from the display session opening,
    /// and a session must not be opened again based on it here: that would activate once more mid-activation and release the session just opened.
    public func handleDisplayChannel(_ channel: DisplayChannel) async {
        guard !stopped, channel != displayChannel else { return }
        displayChannel = channel
        // The device cannot leave streaming unilaterally: the protocol has no mode-change event, and only the host via
        // display.mode.set can change it. Only a monitor while the display source has settled (showing) counts as the device
        // switching lanes unilaterally; the host's own lane switching (re-authorization first returns to the built-in source and then enters streaming)
        // and monitors inside entering/leaving windows are confirmations or stale readbacks and are recorded as such.
        if channel == .monitor, case .showing = sourceState, !isDrivingDeviceTransition {
            logHandler("plugin.display violation reason=unexpected monitor channel", .warning)
            await releaseDeviceSlot(notice: .stopped(.deviceUnavailable))
        } else {
            publish()
        }
        logHandler("plugin.displayChannel channel=\(channel)", .info)
    }

    // MARK: - Preview

    /// Preview focus (the plugin selected for preview in the App): switching to a new plugin delivers displayAvailable to it;
    /// the inspection session being replaced yields. On clear, the inspection session of the original focus yields. The device slot session is not affected by preview
    /// switching.
    public func setPreviewedPlugin(_ pluginID: String?) async {
        guard !stopped, previewedPluginID != pluginID else { return }
        let previous = previewedPluginID
        previewedPluginID = pluginID
        if let pluginID {
            if let display = previewSlot, display.content.pluginID != pluginID {
                await endPreviewSession()
                if case .plugin(let holder) = display.content {
                    await linkServer.sendDisplayNotice(.stopped(.deviceUnavailable), to: holder)
                }
            }
            await linkServer.sendDisplayAvailable(to: pluginID)
        } else if let previous,
                  let display = previewSlot, display.content.pluginID == previous {
            await endPreviewSession()
            if case .plugin = display.content {
                await linkServer.sendDisplayNotice(.stopped(.deviceUnavailable), to: previous)
            }
        }
    }

    /// Device input routing entry (the composition root's input pump feeds events one by one, plugin-link-v1 "input event channel"):
    /// device input is forwarded to the holder only when the plugin source is in place; events arriving from the built-in source inside the entering window are queued first
    /// and replayed after the session is established (the device already reset the input generation when switching lanes, so reset is at the head of the queue); events in a plugin-to-plugin handoff
    /// window belong to the old session that has yielded and are dropped entirely. The name screen and inspection surface have no protocol session
    /// and produce no input. Routing does not fork by content: KEY1–3 go to keyState, joystick facts go to joystickState,
    /// and other mappings return nil and are dropped (for the mapping see DevicePluginKeyEvent+Mapping /
    /// DevicePluginJoystickEvent+Mapping).
    public func deliverDeviceInput(_ event: DevicePluginDisplayInputEvent) async {
        guard !stopped else { return }
        switch sourceState {
        case .builtin, .leaving:
            return
        case .entering(_, let replay):
            guard replay else { return }
            guard pendingDeviceInput.count < Self.pendingDeviceInputLimit else {
                logHandler("plugin.display input dropped reason=entryQueueFull", .warning)
                return
            }
            pendingDeviceInput.append(event)
        case .showing(let content):
            guard case .plugin(let holder) = content else { return }
            await sendInput(event, to: holder)
        }
    }

    private func sendInput(_ event: DevicePluginDisplayInputEvent, to holder: String) async {
        if let keyEvent = DevicePluginKeyEvent(displayInput: event) {
            await linkServer.sendKeyEvent(keyEvent, to: holder)
            return
        }
        guard let joystickEvent = DevicePluginJoystickEvent(displayInput: event) else { return }
        await linkServer.sendJoystickEvent(joystickEvent, to: holder)
    }

    // MARK: - Display source state machine

    /// Open an entering window: call before activate, returns this round's sequence number. Input inside the window is queued or dropped according to `replay`;
    /// after activation returns it must be closed out with the same sequence number (completeEntry / abandonEntry).
    private func beginEntry(_ content: DisplayContent, replay: Bool) -> UInt64 {
        entrySequence &+= 1
        activeEntry = entrySequence
        sourceState = .entering(content: content, replay: replay)
        pendingDeviceInput.removeAll()
        return entrySequence
    }

    private func isActiveEntry(_ sequence: UInt64) -> Bool {
        activeEntry == sequence && sourceState.isEntering
    }

    /// Close out the entering window: the session is established and started has been delivered. Queued input is handled with the semantics at entry time:
    /// replayed when entering from the built-in source (starting with reset, event numbers contiguous), and dropped entirely on handoff. During replay it stays
    /// entering, and newly arriving input keeps queuing and cannot overtake reset; if the session is terminated during replay it is no longer claimed.
    private func completeEntry(
        _ sequence: UInt64, content: DisplayContent, replayTo holder: String?
    ) async {
        guard isActiveEntry(sequence) else { return }
        if case .entering(_, let replay) = sourceState, replay, let holder {
            while isActiveEntry(sequence), !pendingDeviceInput.isEmpty {
                await sendInput(pendingDeviceInput.removeFirst(), to: holder)
            }
        }
        guard isActiveEntry(sequence) else { return }
        pendingDeviceInput.removeAll()
        activeEntry = nil
        sourceState = .showing(content)
        publish()
        await runDeferredRestore()
    }

    /// Cancel an in-flight entry (device lost, leaving, host exit): queued input is voided. When the in-flight activate comes back
    /// it finds by sequence number that the window is gone and no longer establishes a session.
    private func cancelEntry() {
        guard sourceState.isEntering else { return }
        activeEntry = nil
        sourceState = .builtin
        pendingDeviceInput.removeAll()
        publish()
    }

    /// Whether the host-side preconditions still hold after entering activation returns: the device has not left and the Mac is not screen-off.
    /// Whether the device is available right now is decided by the result of activate, not by the possibly lagging isDeviceAvailable.
    private var entryAdmissionHolds: Bool {
        !isDeviceLeaving && hostDisplayAsleep != true
    }

    /// The entry loses its precondition after activation returns (selected source changed, Mac screen-off, device left): no session is established,
    /// the just-activated device surface is released, and the invitation is re-issued per the current selection. The plugin receives a business rejection and the connection is kept.
    private func abandonEntry(
        _ sequence: UInt64,
        pluginID: String,
        sink: any DevicePluginDisplaySinkPort,
        reason: DevicePluginDisplayStartDeniedReason
    ) async {
        guard isActiveEntry(sequence) else { return }
        activeEntry = nil
        sourceState = .builtin
        pendingDeviceInput.removeAll()
        publish()
        await deactivateDeviceSurface(sink)
        await linkServer.sendDisplayNotice(.startDenied(reason), to: pluginID)
        await restoreSelection()
    }

    /// The name screen is abandoned during activation: the entering window is voided and the just-activated device surface released; a deferred
    /// invitation (the plugin requested display inside the window) continues after settling.
    private func abandonNameCardEntry(
        _ sequence: UInt64, sink: any DevicePluginDisplaySinkPort
    ) async {
        guard isActiveEntry(sequence) else { return }
        activeEntry = nil
        sourceState = .builtin
        pendingDeviceInput.removeAll()
        publish()
        await deactivateDeviceSurface(sink)
        await runDeferredRestore()
    }

    /// The host drives the device into streaming: inbound channel changes during this are confirmations of the host's action, not the device switching lanes.
    private func activateDeviceSurface(
        _ sink: any DevicePluginDisplaySinkPort, fps: Int
    ) async -> DevicePluginDisplayActivation {
        deviceTransitionDrivers += 1
        let activation = await sink.activate(fps: fps)
        deviceTransitionDrivers -= 1
        return activation
    }

    private func deactivateDeviceSurface(
        _ sink: any DevicePluginDisplaySinkPort
    ) async {
        deviceTransitionDrivers += 1
        await sink.deactivate()
        deviceTransitionDrivers -= 1
    }

    /// Restoration of the selected source deferred in a transitional state: after settling, re-invite per the selection at that time. When the device is unavailable or
    /// screen-off, do not try; restore on the ready / wake edge.
    private func runDeferredRestore() async {
        guard deferredRestore else { return }
        deferredRestore = false
        guard canHostScreenSlot else { return }
        await restoreSelection()
    }

    // MARK: - Slot and session access

    private var screenHolderDescription: String {
        livePluginID(in: .device) ?? ""
    }

    private func display(in target: DisplayTarget) -> DisplaySlot? {
        switch target {
        case .device: deviceSlot
        case .preview: previewSlot
        }
    }

    private func setDisplay(_ display: DisplaySlot?, in target: DisplayTarget) {
        switch target {
        case .device: deviceSlot = display
        case .preview: previewSlot = display
        }
    }

    /// The live slot the plugin currently stands behind; the name screen does not count as a protocol session.
    private func livePluginID(in target: DisplayTarget) -> String? {
        guard case .plugin(let pluginID) = display(in: target)?.content else { return nil }
        return pluginID
    }

    private func nameCardPluginID(in target: DisplayTarget) -> String? {
        guard case .nameCard(let pluginID) = display(in: target)?.content else { return nil }
        return pluginID
    }

    private func slot(of pluginID: String) -> DisplayTarget? {
        for target in DisplayTarget.allCases where livePluginID(in: target) == pluginID {
            return target
        }
        return nil
    }

    private func display(of pluginID: String) -> DisplaySlot? {
        guard let target = slot(of: pluginID) else { return nil }
        return display(in: target)
    }

    /// The exit for inspection session termination. The device slot goes through releaseDeviceSlot: there the device must also be driven
    /// back to the built-in source and the confirmation awaited.
    /// Publish first and then wait for the release, so the page reflects at once that the slot is empty. hostEnded = host-terminated (preview switch):
    /// the plugin does not yet know, so record the former holder and time, and through it late in-flight frames while the terminal state is in transit enter
    /// the grace drop; a plugin's own yield is not recorded — it announced itself that it will send no more frames. The name screen has no protocol session
    /// and records no grace.
    private func endPreviewSession(hostEnded: Bool = true) async {
        guard let display = previewSlot else { return }
        let holder = livePluginID(in: .preview)
        if let holder, hostEnded {
            lateSessions[.preview] = LateSessionRecord(holder: holder, endedAt: ContinuousClock().now)
        } else {
            lateSessions[.preview] = nil
        }
        setDisplay(nil, in: .preview)
        publish()
        await display.sink.deactivate()
    }

    /// The single exit for device slot session termination: first cut off all signals that presuppose a session (clearing the slot stops
    /// frame and PCM admission, switching the display source to `.leaving` stops input routing and stops the speaker), then deliver the terminal state
    /// to the holder, and finally release the device surface and wait for the device to confirm return to the built-in source — deactivate internally waits for the mode to settle.
    /// During confirmation new sessions are not accepted and invitations for the selected source are deferred; after settling it returns to `.builtin` and then restores.
    /// `notice` is the terminal state for the holder; pass nil in contexts such as the connection already dropped or the session rebuilt on a surface change.
    /// Returns the terminated content; returns nil when the device slot was already empty.
    @discardableResult
    private func releaseDeviceSlot(
        hostEnded: Bool = true,
        notice: DevicePluginDisplayNotice?
    ) async -> DisplayContent? {
        guard let display = deviceSlot else { return nil }
        let holder = livePluginID(in: .device)
        if let holder, hostEnded {
            lateSessions[.device] = LateSessionRecord(holder: holder, endedAt: ContinuousClock().now)
        } else {
            lateSessions[.device] = nil
        }
        setDisplay(nil, in: .device)
        activeEntry = nil
        pendingDeviceInput.removeAll()
        sourceState = .leaving(content: display.content)
        publish()
        if let holder, let notice {
            await linkServer.sendDisplayNotice(notice, to: holder)
        }
        await speakerSink.stopSpeaker()
        // The device surface was activated on the display surface recorded in this slot, and is released on that same surface.
        await deactivateDeviceSurface(display.sink)
        guard sourceState.isLeaving else { return display.content }
        sourceState = .builtin
        publish()
        await runDeferredRestore()
        return display.content
    }

    /// Whether the former holder's in-flight frame/component tree falls within either slot's grace window: if so it is silently dropped as stale,
    /// otherwise it is still a timing violation; a plugin that never held a session gets no grace.
    private func isWithinLateFrameGrace(pluginID: String) -> Bool {
        for record in lateSessions.values where record.holder == pluginID {
            let elapsed = record.endedAt.duration(to: ContinuousClock().now) / .seconds(1)
            if elapsed < configuration.lateFrameGrace {
                return true
            }
        }
        return false
    }

    private func handleFrame(_ event: DevicePluginFrameEvent) async {
        guard !stopped else { return }
        let id = event.pluginID
        guard let slotDisplay = display(of: id) else {
            if isWithinLateFrameGrace(pluginID: id) {
                logHandler("plugin.display frame dropped id=\(id) reason=late after session end", .debug)
                return
            }
            logHandler("plugin.display violation id=\(id) reason=frame without an active session", .warning)
            await linkServer.closeForProtocolViolation(pluginID: id, message: "display frame without an active display session")
            return
        }
        if let rejection = DevicePluginDisplayFrameValidator.validate(
            jpeg: event.jpeg,
            expectedWidth: slotDisplay.parameters.width,
            expectedHeight: slotDisplay.parameters.height,
            maxBytes: slotDisplay.parameters.maxFrameBytes)
        {
            // A bad payload gets a payload-level report: the producer is informed, and the connection and the active session are kept.
            logHandler("plugin.display frame rejected id=\(id) code=\(rejection.rawValue)", .warning)
            await linkServer.sendDisplayNotice(.frameRejected(rejection), to: id)
            return
        }
        // The name screen is still within its minimum dwell: this frame keeps only the latest one and is sent at the deadline.
        if holdFrameIfResident(pluginID: id, jpeg: event.jpeg) {
            return
        }
        // Make the preview copy before forwarding: yield does not wait for the consumer (latest-wins), so the forwarding path is not held up.
        previewContinuation.yield(DevicePluginPreviewFrame(
            pluginID: id, jpeg: event.jpeg, parameters: slotDisplay.parameters))
        await slotDisplay.sink.submitFrame(jpeg: event.jpeg, from: id)
        // The inspection session has frames flowing while the device slot is idle: probe to move up on a throttle, tightening up inspection surface stickiness.
        // The probe runs after forwarding, so the current frame is not delayed by the IPC round trip.
        if slot(of: id) == .preview, deviceSlot == nil {
            await promotePreviewSessionIfDue()
        }
    }

    /// A component tree has the same admission as pixel frames: only the session holder can draw; after rendering it is forwarded with the same validation as frames.
    private func handleView(_ event: DevicePluginViewEvent) async {
        guard !stopped else { return }
        let id = event.pluginID
        guard let viewDisplay = display(of: id) else {
            if isWithinLateFrameGrace(pluginID: id) {
                logHandler("plugin.display view dropped id=\(id) reason=late after session end", .debug)
                return
            }
            logHandler("plugin.display violation id=\(id) reason=view without an active session", .warning)
            await linkServer.closeForProtocolViolation(pluginID: id, message: "displayView without an active display session")
            return
        }
        guard let viewRenderer, let packageRoot = await packageRoot(id) else {
            logHandler("plugin.display view dropped id=\(id) reason=no renderer", .warning)
            return
        }
        // Throttle: component trees arriving during the wait keep only the latest one in the stream (bufferingNewest(1)).
        let clock = ContinuousClock()
        if let lastViewRender {
            let wait = configuration.viewRenderMinimumInterval - lastViewRender.duration(to: clock.now) / .seconds(1)
            if wait > 0 { try? await nap(wait) }
        }
        lastViewRender = clock.now
        guard let jpeg = await viewRenderer.renderFrame(
            event.view, packageRoot: packageRoot, parameters: viewDisplay.parameters) else {
            logHandler("plugin.display view render failed id=\(id)", .error)
            return
        }
        // During rendering the session may have changed hands or ended: re-judge by the present facts.
        guard display(of: id) != nil else { return }
        await handleFrame(DevicePluginFrameEvent(pluginID: id, jpeg: jpeg))
    }
}
