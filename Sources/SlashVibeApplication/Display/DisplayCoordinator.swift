import Combine
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
public final class DisplayCoordinator: ObservableObject {
    @Published public private(set) var presentationSnapshot: DisplayPresentationSnapshot = .disconnected
    @Published public private(set) var screenSnapshot: DisplayStateSnapshot = .empty

    private var storedConnectionState: ScreenConnectionState = .disconnected
    private var storedDisplayState = DisplayState()
    private var storedLastSnapshot: DisplaySnapshot?
    private var storedLastSentAt: Date?
    private var storedLastAppliedSequence: UInt64?
    private var lastPublishedContent: DisplaySnapshot?
    // Do not use @Published: navigation state is subscribed to separately, so changing pages does not trigger a whole-page SwiftUI refresh of views observing this coordinator.
    private var storedNavigationState: DisplayNavigationState? {
        didSet { if oldValue != storedNavigationState { navigationSubject.send(storedNavigationState) } }
    }
    private let navigationSubject = CurrentValueSubject<DisplayNavigationState?, Never>(nil)

    public var connectionState: ScreenConnectionState { presentationSnapshot.connectionState }
    public var displayState: DisplayState { screenSnapshot.displayState }
    public var lastSnapshot: DisplaySnapshot? { screenSnapshot.lastSnapshot }
    public var lastSentAt: Date? { storedLastSentAt }
    /// Snapshot sequence number most recently committed by the device. It may lag behind the latest local rebuild, which is still in flight.
    public var lastAppliedSequence: UInt64? { storedLastAppliedSequence }
    public var navigationState: DisplayNavigationState? { storedNavigationState }
    /// Page and detail task reported by the device, for the simulated device mirror to follow; returns to nil on disconnect or device change.
    public var navigationStates: AnyPublisher<DisplayNavigationState?, Never> {
        navigationSubject.eraseToAnyPublisher()
    }

    private let voiceCoordinator: any DisplayVoiceStateSource
    private let taskObservation: (any AgentMonitorSnapshotSource)?
    private let questionResponsePort: (any AgentMonitorQuestionPort)?
    private let displayBuilder: any DisplaySnapshotBuilder
    private let transport: any ScreenRuntimeTransport
    private let projectionPublisher: any DisplayProjectionPort
    private let endpointStore: DeviceEndpointStore
    private let inputRouter: ScreenInputRouter
    /// Key mapping layer; nil when there is no mapping source, and keys go directly into the router.
    private var keymapGate: KeymapInputGate?
    private let voiceInputResetHandler: @MainActor () -> Void
    private let txBatteryHandler: @MainActor (USBTXBattery, EndpointBindingGeneration) -> Void
    private let voiceTargetResolver: VoiceTargetResolver
    private var hostScroll: HostConversationScrollCoordinator?
    private let hostSessionHandoff: HostSessionHandoffCoordinator
    private let questionWorkflow = ScreenQuestionWorkflow()
    /// Dictation inside the Screen's Other row; with no voice port, pressing a candidate produces no round.
    private let screenOtherDictation: (any DisplayOtherDictationPort)?
    /// The in-progress Other round: candidate, task, and the write task for the round-open confirmation (the terminal state waits for it to finish writing).
    private struct ScreenOtherRound {
        let candidate: USBInputReport.OtherCandidate
        let taskID: UInt64
        let generation: EndpointBindingGeneration
        var startSend: Task<Void, Never>?
    }
    private var screenOtherRound: ScreenOtherRound?
    private let projector: any DisplayProjector
    private let tokenMetricsObservation: (any TokenMetricsStreamSource)?
    private let tokenMetricsReader: (any TokenMetricsSnapshotSource)?
    private let quotaDiagnostic: @Sendable (String, [String: String]) -> Void
    /// Read each time the list is rebuilt; after the user switches it in Settings, it takes effect from the next list refresh.
    private let sessionOrdering: @MainActor () -> AgentSessionOrdering
    private let snapshotScheduler: DisplaySnapshotScheduler

    private var cancellables: Set<AnyCancellable> = []
    private var inboundTask: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?
    private var taskObservationTask: Task<Void, Never>?
    private var elapsedTimeTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var tokenMetricsTask: Task<Void, Never>?
    private var hasStarted = false
    private var sequence: UInt64 = 0
    private var consecutiveTransportFailures = 0
    private var preferredPage: DisplayPage = .glance
    private var selectedTokenProvider: AgentProvider?
    private var lastObservedVoiceState: DisplayVoiceActivity = .idle
    private var tokenMetricsSnapshot = TokenMetricsSnapshot()
    private var agentMonitorSnapshot = AgentMonitorSnapshot()
    private var readyCompletionAfter: Date = .distantFuture
    /// Session list ordering memory (freshness, effective activity, device-read, debounce); in memory only.
    private var orderingMemory = SessionListOrderingMemory()
    /// The most recent operation on the device (key, joystick, page change); within 5 seconds it counts as browsing and the list does not reorder for now.
    private var lastDeviceInputAt: Date?
    private var orderingWakeTask: Task<Void, Never>?
    private static let browsingQuietPeriod: TimeInterval = 5
    private let logHandler: @Sendable (String, LogLevel) -> Void
    private var screenEndpointPolicy: DeviceEndpointPolicy
    private var publishedInteractionBindings = PublishedInteractionBindings()

    public init(
        voiceCoordinator: any DisplayVoiceStateSource,
        taskObservation: (any AgentMonitorSnapshotSource)? = nil,
        questionResponsePort: (any AgentMonitorQuestionPort)? = nil,
        displayBuilder: any DisplaySnapshotBuilder,
        transport: any ScreenRuntimeTransport,
        projectionPublisher: any DisplayProjectionPort,
        endpointStore: DeviceEndpointStore,
        physicalControlEventHandler: @escaping @MainActor (PhysicalControlEventKind) -> Void = { _ in },
        voiceInputHandler: (@MainActor (PhysicalControlEventKind, VoiceTarget, USBInputReport.OtherCandidate?) -> Void)? = nil,
        screenOtherDictation: (any DisplayOtherDictationPort)? = nil,
        voiceRoutingPolicy: VoiceRoutingPolicy = .presentedDetail,
        newConversationChordHandler: (@MainActor (Bool) -> Void)? = nil,
        undoCurrentInputHandler: @escaping @MainActor () -> Void = {},
        voiceInputResetHandler: @escaping @MainActor () -> Void = {},
        txBatteryHandler: @escaping @MainActor (USBTXBattery, EndpointBindingGeneration) -> Void = { _, _ in },
        projector: any DisplayProjector = DefaultDisplayProjector(),
        tokenMetricsObservation: (any TokenMetricsStreamSource)? = nil,
        tokenMetricsReader: (any TokenMetricsSnapshotSource)? = nil,
        sleepClock: any SleepClock = ContinuousSleepClock(),
        snapshotRebuildDebounceDuration: Duration = .milliseconds(120),
        snapshotRebuildMinimumInterval: TimeInterval = 0.5,
        externalAppFocus: (any HostApplicationFocusPort)? = nil,
        jumpPort: (any JumpAnchorExecutionPort)? = nil,
        hostScrollPort: (any HostConversationScrollPort)? = nil,
        logHandler: (@Sendable (String, LogLevel) -> Void)? = nil,
        quotaDiagnostic: @escaping @Sendable (String, [String: String]) -> Void = { _, _ in },
        sessionOrdering: @escaping @MainActor () -> AgentSessionOrdering = { .default },
        keymap: (@MainActor () -> Keymap)? = nil,
        frontmostApplication: @escaping @MainActor () -> String? = { nil },
        keymapActionHandler: @escaping @MainActor (KeymapAction) -> Void = { _ in },
        keymapClock: any SleepClock = ContinuousSleepClock()
    ) {
        self.sessionOrdering = sessionOrdering
        self.voiceCoordinator = voiceCoordinator
        self.voiceInputResetHandler = voiceInputResetHandler
        self.txBatteryHandler = txBatteryHandler
        self.taskObservation = taskObservation
        self.questionResponsePort = questionResponsePort
        self.displayBuilder = displayBuilder
        self.transport = transport
        self.projectionPublisher = projectionPublisher
        self.endpointStore = endpointStore
        let voiceTargetResolver = VoiceTargetResolver(policy: voiceRoutingPolicy)
        self.voiceTargetResolver = voiceTargetResolver
        self.screenOtherDictation = screenOtherDictation
        self.screenEndpointPolicy = DeviceEndpointPolicy(
            registry: endpointStore.endpointRegistry,
            expectedBindingGeneration: nil
        )
        self.projector = projector
        self.tokenMetricsObservation = tokenMetricsObservation
        self.tokenMetricsReader = tokenMetricsReader
        self.quotaDiagnostic = quotaDiagnostic
        self.snapshotScheduler = DisplaySnapshotScheduler(
            sleepClock: sleepClock,
            rebuildDebounceDuration: snapshotRebuildDebounceDuration,
            rebuildMinimumInterval: snapshotRebuildMinimumInterval,
            logHandler: logHandler
        )
        let resolvedLogHandler = logHandler ?? { _, _ in }
        self.logHandler = resolvedLogHandler
        let hostSessionHandoff = HostSessionHandoffCoordinator(
            externalAppFocus: externalAppFocus,
            jumpPort: jumpPort,
            log: resolvedLogHandler,
            onJumpCompleted: { anchor in
                do {
                    try hostScrollPort?.prepare(for: anchor)
                    resolvedLogHandler("host scroll calibrated after handoff", .info)
                } catch {
                    resolvedLogHandler("host scroll calibration unavailable after handoff: \(error)", .warning)
                }
            },
            onOpenSettled: { action, generation, taken in
                Self.sendOutcome(
                    .openHostSession,
                    operationNumber: action.operationNumber,
                    taskID: action.taskID,
                    outcome: taken ? .succeeded : .failed,
                    bindingGeneration: generation,
                    transport: transport,
                    log: resolvedLogHandler
                )
            }
        )
        self.hostSessionHandoff = hostSessionHandoff
        let inputRouter = ScreenInputRouter(contextualHandler: { kind, input in
            if kind == .pushToTalkPressed,
               hostSessionHandoff.shouldBlockVoiceStart(
                   taskID: input?.target?.taskID, activity: voiceCoordinator.voiceActivity
               ) {
                resolvedLogHandler("Device voice capture rejected: host session handoff is not ready", .warning)
                return
            }
            if let voiceInputHandler {
                voiceInputHandler(
                    kind,
                    voiceTargetResolver.resolve(input, handoff: hostSessionHandoff),
                    input?.otherCandidate)
            } else {
                physicalControlEventHandler(kind)
            }
        }, newConversationChordHandler: newConversationChordHandler,
           key3DoubleClickHandler: undoCurrentInputHandler)
        self.inputRouter = inputRouter
        if let keymap {
            let router = inputRouter
            self.keymapGate = KeymapInputGate(
                keymap: keymap, frontmostApp: frontmostApplication,
                screenOwnsCoreActions: { [weak self] in self?.storedNavigationState?.page == .detail },
                voiceActive: { [voiceCoordinator] in [.preparing, .connecting, .recording].contains(voiceCoordinator.voiceActivity) },
                clock: keymapClock
            ) { output in
                switch output {
                case .forward(let input): router.handle(input)
                case .dispatch(let kind, let input): router.dispatch(kind, input: input)
                case .undo: router.undo()
                case .perform(let action): keymapActionHandler(action)
                }
            }
        }
        if let hostScrollPort {
            let handoff = self.hostSessionHandoff
            self.hostScroll = HostConversationScrollCoordinator(
                port: hostScrollPort,
                canScroll: { [weak self] taskID in
                    guard let self else { return false }
                    return handoff.scrollAnchor(taskID: taskID, requireCompleted: true) != nil
                        && !self.publishedInteractionBindings.hasSelectableWaitingOptions(forTaskID: taskID)
                },
                log: resolvedLogHandler
            )
        }

    }

    deinit {
        inboundTask?.cancel()
        commitTask?.cancel()
        taskObservationTask?.cancel()
        elapsedTimeTask?.cancel()
        connectionTask?.cancel()
        tokenMetricsTask?.cancel()
    }

    public func start() {
        logHandler("start requested hasStarted=\(hasStarted)", .info)
        guard !hasStarted else { return }
        hasStarted = true

        bindInputs()

        if let taskObservation {
            taskObservationTask = Task { [weak self] in
                let snapshots = await taskObservation.makeSnapshotStream()
                for await snapshot in snapshots {
                    guard let self else { return }
                    self.agentMonitorSnapshot = snapshot
                    self.questionWorkflow.reconcile(with: snapshot)
                    self.scheduleSnapshotRebuild(reason: "agent-monitor", forceSend: false)
                }
            }
        }

        connectionTask = Task { [weak self] in
            guard let self else { return }
            await transport.start()
            for await state in transport.connectionStates {
                self.handleConnectionState(state)
            }
        }

        inboundTask = Task { [weak self] in
            guard let self else { return }
            for await observation in transport.inboundEvents {
                self.handleInboundObservation(observation)
            }
        }

        let publisher = projectionPublisher
        commitTask = Task { [weak self] in
            let commits = await publisher.commits
            for await commit in commits {
                self?.handleProjectionCommit(commit)
            }
        }

        if let tokenMetricsObservation {
            tokenMetricsTask = Task { [weak self] in
                let snapshots = await tokenMetricsObservation.makeTokenMetricsStream()
                for await snapshot in snapshots {
                    guard let self, !Task.isCancelled else { return }
                    self.tokenMetricsSnapshot = snapshot
                    self.scheduleSnapshotRebuild(reason: "token-metrics", forceSend: false)
                }
            }
        } else if let tokenMetricsReader {
            tokenMetricsTask = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        let snapshot = try await tokenMetricsReader.readSnapshot(now: Date())
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            self.tokenMetricsSnapshot = snapshot
                            self.scheduleSnapshotRebuild(reason: "token-metrics", forceSend: false)
                        }
                    } catch {
                        self?.logHandler("Token metrics unavailable: \(error.localizedDescription)", .warning)
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            self.tokenMetricsSnapshot = Self.staleTokenMetricsSnapshot(from: self.tokenMetricsSnapshot)
                            if !self.tokenMetricsSnapshot.providers.isEmpty {
                                self.scheduleSnapshotRebuild(reason: "token-metrics-stale", forceSend: false)
                            }
                        }
                    }
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }

        elapsedTimeTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard let self else { return }
                guard self.storedConnectionState.phase == .ready,
                      self.agentMonitorSnapshot.presences.values.contains(where: {
                          if case .working? = $0.currentMainTurn?.state { return true }
                          return false
                      }) else { continue }
                self.scheduleSnapshotRebuild(reason: "elapsed-time", forceSend: false)
            }
        }

        rebuildSnapshot(reason: "startup", forceSend: true)
    }

    public func stop() async {
        guard hasStarted else { return }
        hasStarted = false
        readyCompletionAfter = .distantFuture
        orderingWakeTask?.cancel()
        orderingWakeTask = nil
        voiceTargetResolver.reset()
        storedNavigationState = nil
        screenOtherRound = nil
        voiceInputResetHandler()
        keymapGate?.reset()
        inputRouter.reset()
        hostScroll?.resetSession()
        hostSessionHandoff.reset()

        let tasks = [
            inboundTask,
            taskObservationTask,
            elapsedTimeTask,
            connectionTask,
            tokenMetricsTask,
        ].compactMap { $0 } + snapshotScheduler.cancel()
        tasks.forEach { $0.cancel() }
        inboundTask = nil
        taskObservationTask = nil
        elapsedTimeTask = nil
        connectionTask = nil
        tokenMetricsTask = nil
        cancellables.removeAll()

        await transport.stop()
        for task in tasks {
            await task.value
        }
    }

    public var tutorial: DeviceTutorialCoordinator?
    private var tutorialBoard: TaskBoardSnapshot?
    private var tutorialMinimumSequence: UInt64 = 0
    private var appliedTutorialSequence: UInt64?

    /// Forward tutorial input diagnostics, dropping it when the generation does not match (the transport callback comes from an old binding).
    /// The caller only handles the thread hop; the source of truth for the generation check is maintained here.
    public func applyTutorialInputDiagnostics(
        _ input: ScreenDebugInputDiagnostics,
        transportBindingGeneration generation: EndpointBindingGeneration
    ) {
        guard connectionState.bindingGeneration == generation else { return }
        if let tutorial, input.submitted != lastLoggedTutorialInputCount {
            lastLoggedTutorialInputCount = input.submitted
            logHandler("tutorial input diagnostics step=\(tutorial.snapshot.step) ready=\(tutorial.snapshot.ready) inputReady=\(input.ready) submitted=\(input.submitted) last=\(input.lastSubmitted) resets=\(input.resets) boardAcknowledged=\(tutorialBoardAcknowledged) applied=\(storedLastAppliedSequence ?? 0) minimum=\(tutorialMinimumSequence)", .info)
        }
        tutorial?.inputDiagnostics(input)
    }
    private var lastLoggedTutorialInputCount: UInt32?

    @discardableResult
    public func applyTutorialJoystickDirection(
        _ direction: PhysicalControlEventKind?,
        transportBindingGeneration generation: EndpointBindingGeneration,
        sourceChanged: Bool = false,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard screenEndpointPolicy.isReady,
              connectionState.bindingGeneration == generation,
              tutorialBoardAcknowledged, let tutorial else { return false }
        let previousCount = tutorial.snapshot.scrollCount
        let accepted = tutorial.joystickDirection(direction, sourceChanged: sourceChanged, now: now)
        if tutorial.snapshot.scrollCount != previousCount {
            logHandler("tutorial raw joystick direction=\(direction?.rawValue ?? "center") scrollCount=\(tutorial.snapshot.scrollCount) step=\(tutorial.snapshot.step)", .info)
        }
        return accepted
    }

    public var tutorialBoardAcknowledged: Bool {
        guard screenEndpointPolicy.isReady, tutorialBoard != nil,
              let appliedTutorialSequence, appliedTutorialSequence >= tutorialMinimumSequence else { return false }
        return true
    }
    /// An available input route, not a claim that a separate wireless controller is online.
    public var tutorialInputAvailable: Bool {
        screenEndpointPolicy.isReady && storedConnectionState.deviceInfo?.supportsInputReturn == true
    }
    public func setTutorialBoard(_ board: TaskBoardSnapshot?) {
        var previous = tutorialBoard
        previous?.generatedAt = board?.generatedAt ?? .distantPast
        let changed = previous != board
        tutorialBoard = board
        logHandler("tutorial board active=\(board != nil)", .info)
        if changed {
            tutorialMinimumSequence = sequence + 1
            appliedTutorialSequence = nil
            tutorial?.invalidateDeviceNavigation()
        }
        scheduleSnapshotRebuild(reason: "tutorial", forceSend: true)
    }

    /// Tutorial options retain the same rendered-snapshot validation as live questions.
    static func tutorialInteractionMatches(_ action: ScreenSemanticInteractionAction,
                                           rendered: TaskCardInteractionSnapshot) -> Bool {
        switch action.kind {
        case .submitWaitingOption:
            guard rendered.kind == .waiting, rendered.waitingID == action.waitingID else { return false }
            guard action.choices == nil else { return true }
            return rendered.options.contains { $0.id == action.optionID && $0.kind == action.optionKind }
        case .openHostSession, .returnHostSession:
            return rendered.kind == .hostHandoff
        case .previousQuestion:
            // A tutorial question has only one question and no back slot.
            return false
        }
    }

    /// A tutorial question is single choice only: the device's checkbox bitmap is normalized to that stable option ID, and the simulated screen gives the ID directly.
    static func tutorialSelectionAction(
        _ action: ScreenSemanticInteractionAction,
        rendered: TaskCardInteractionSnapshot
    ) -> ScreenSemanticInteractionAction? {
        if action.choices != nil {
            guard let selection = selection(from: action, rendered: rendered),
                  selection.count == 1,
                  let optionID = selection.first else { return nil }
            return ScreenSemanticInteractionAction(
                kind: .submitWaitingOption, optionKind: .normal, taskID: action.taskID,
                snapshotSequence: action.snapshotSequence, waitingID: action.waitingID,
                optionID: optionID, operationNumber: action.operationNumber)
        }
        guard action.optionID != 0,
              rendered.options.contains(where: { $0.id == action.optionID }) else { return nil }
        return action
    }

    /// Mac-side physical-control events are first handed to the tutorial: the tutorial decides whether to consume; consumed events and the one that just triggered the tutorial display
    /// go no further, and the rest enter voice routing as usual.
    public func routePhysicalControlEventForTutorial(_ event: PhysicalControlEvent) -> Bool {
        guard let tutorial else { return false }
        let wasStartPage = tutorial.snapshot.step == .collection
        let consumed = tutorial.consume(event)
        logHandler("tutorial input source=\(event.source) kind=\(event.kind) ready=\(tutorial.snapshot.ready) step=\(tutorial.snapshot.step) consumed=\(consumed)", .info)
        return wasStartPage || consumed
    }

    private func bindInputs() {
        voiceCoordinator.voiceActivityPublisher
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                let forceSend = snapshot != self.lastObservedVoiceState
                self.lastObservedVoiceState = snapshot
                if forceSend {
                    self.scheduleSnapshotRebuild(
                        reason: "overlay-phase",
                        forceSend: true
                    )
                } else {
                    self.scheduleSnapshotRebuild(reason: "overlay-update", forceSend: false)
                }
            }
            .store(in: &cancellables)
    }

    /// An operation on the device (keys, joystick, and page changes are all received here): within 5 seconds the list does not reorder for now, and reorders once after things are still.
    public func noteDeviceInput(now: Date = Date()) {
        lastDeviceInputAt = now
        scheduleOrderingWake(now: now, browsing: true)
    }

    /// Browsing: staying on the detail page, or having had an operation within 5 seconds.
    private func isBrowsingDevice(now: Date) -> Bool {
        if storedNavigationState?.page == .detail { return true }
        guard let lastDeviceInputAt else { return false }
        return now.timeIntervalSince(lastDeviceInputAt) < Self.browsingQuietPeriod
    }

    /// Opening a session's detail on the device counts as having seen it on the device (read state on the computer is not synced to the device).
    private func markDetailViewedOnDevice(_ state: DisplayNavigationState) {
        guard state.page == .detail else { return }
        for presence in agentMonitorSnapshot.presences.values {
            let card = AgentMonitorDisplayProjection.cardID(for: presence.id)
            if TaskCardInteractionIdentifiers.taskID(for: card) == state.detailTaskID {
                orderingMemory.markViewedOnDevice(cardID: card, at: Date())
                return
            }
        }
    }

    /// Reorder at the due time: browsing has been still for 5 seconds, a read-retention expiry, a debounce expiry, a freshness expiry — take the earliest.
    private func scheduleOrderingWake(now: Date, browsing: Bool) {
        var wake = orderingMemory.nextChange(after: now)
        if browsing, let lastDeviceInputAt {
            let quietEnd = lastDeviceInputAt.addingTimeInterval(Self.browsingQuietPeriod)
            if quietEnd > now { wake = min(wake ?? quietEnd, quietEnd) }
        }
        orderingWakeTask?.cancel()
        guard let wake, hasStarted else { orderingWakeTask = nil; return }
        let delay = max(0.05, wake.timeIntervalSince(now))
        orderingWakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled else { return }
            self?.scheduleSnapshotRebuild(reason: "session-order-wake", forceSend: false)
        }
    }

    private func scheduleSnapshotRebuild(reason: String, forceSend: Bool) {
        snapshotScheduler.scheduleRebuild(reason: reason, forceSend: forceSend) { [weak self] reason, force in
            self?.rebuildSnapshot(reason: reason, forceSend: force)
        }
    }

    private func rebuildSnapshot(reason: String, forceSend: Bool) {
        sequence += 1
        let generatedAt = Date()
        let voiceActivity = voiceCoordinator.voiceActivity
        let previousSelection = storedLastSnapshot?.taskBoard?.selectedCardID
        orderingMemory.observe(agentMonitorSnapshot.presences.values, now: generatedAt)
        let browsing = isBrowsingDevice(now: generatedAt)
        scheduleOrderingWake(now: generatedAt, browsing: browsing)
        var taskBoard = AgentMonitorDisplayProjection(
            readyCompletionAfter: readyCompletionAfter, ordering: sessionOrdering(),
            memory: orderingMemory, frozen: browsing
        ).makeTaskBoard(
            from: agentMonitorSnapshot,
            selectedCardID: previousSelection,
            previousOrder: storedLastSnapshot?.taskBoard?.cards.map(\.id) ?? [],
            questionProgressByCardID: questionWorkflow.questionProgressByCardID,
            generatedAt: generatedAt
        )
        if let tutorialBoard { taskBoard = tutorialBoard }
        taskBoard.tokenMetrics = tutorialBoard == nil ? tokenMetricsSnapshot : tutorialBoard?.tokenMetrics
        let projection = projector.project(
            sequence: sequence,
            input: DisplayProjectionInput(
                preferredPage: preferredPage,
                selectedTokenProvider: selectedTokenProvider,
                endpointStatus: screenEndpointPolicy.status,
                taskBoard: taskBoard,
                voiceState: voiceActivity,
                audioLevelWindow: voiceCoordinator.audioLevelWindow
            ),
            generatedAt: generatedAt
        )
        let projectedSnapshot = projection.snapshot
        var snapshot = displayBuilder.makeSnapshot(
            sequence: projectedSnapshot.sequence,
            mode: projectedSnapshot.mode,
            waveform: projectedSnapshot.waveform,
            generatedAt: projectedSnapshot.generatedAt
        )
        snapshot.taskBoard = projectedSnapshot.taskBoard
        snapshot.tokenAudit = projectedSnapshot.tokenAudit
        snapshot.tokenMetrics = projectedSnapshot.taskBoard?.tokenMetrics ?? projectedSnapshot.tokenMetrics
        snapshot.fault = projectedSnapshot.fault
        var updatedDisplayState = projection.displayState
        updatedDisplayState.snapshot = snapshot
        storedDisplayState = updatedDisplayState
        storedLastSnapshot = snapshot
        snapshotScheduler.noteRebuilt()
        commitScreenSnapshot()

        scheduleSnapshotSend(force: forceSend, reason: reason)
    }

    private func scheduleSnapshotSend(force: Bool, reason: String) {
        snapshotScheduler.scheduleSend(force: force, reason: reason) { [weak self] force, reason in
            guard let self else { return false }
            let targetSequence = storedLastSnapshot?.sequence
            await sendCurrentSnapshot(force: force, reason: reason)
            return storedLastSnapshot?.sequence != targetSequence
        }
    }

    private func commitPresentationSnapshot() {
        let nextSnapshot = DisplayPresentationSnapshot(connectionState: storedConnectionState)
        guard nextSnapshot != presentationSnapshot else { return }
        presentationSnapshot = nextSnapshot
    }

    private func commitScreenSnapshot() {
        let nextSnapshot = DisplayStateSnapshot(
            displayState: storedDisplayState,
            lastSnapshot: storedLastSnapshot
        )
        guard nextSnapshot != screenSnapshot else { return }
        screenSnapshot = nextSnapshot
    }

    private static func contentComparableSnapshot(_ snapshot: DisplaySnapshot) -> DisplaySnapshot {
        var comparable = snapshot
        comparable.sequence = 0
        comparable.generatedAt = .distantPast
        if var metrics = comparable.tokenMetrics {
            metrics.providers = metrics.providers.map { provider in
                var provider = provider
                provider.updatedAt = nil
                return provider
            }
            comparable.tokenMetrics = metrics
        }
        if var waveform = comparable.waveform {
            waveform.levelBars = []
            waveform.peak = 0
            waveform.capturedAt = .distantPast
            comparable.waveform = waveform
        }
        return comparable
    }

    private func sendCurrentSnapshot(force: Bool, reason: String) async {
        // Only snapshots carrying a dashboard are sent to the device; other display modes are left to the in-app screen view.
        guard let snapshot = storedLastSnapshot, snapshot.taskBoard != nil else { return }
        let endpointPolicy = screenEndpointPolicy
        guard endpointPolicy.isReady,
              let generation = endpointPolicy.expectedBindingGeneration else {
            quotaDiagnostic("screen.gate", ["status": "blocked", "reason": "endpoint_not_ready"])
            return
        }
        quotaDiagnostic("screen.gate", ["status": "ready", "sequence": String(snapshot.sequence)])
        guard screenEndpointPolicy == endpointPolicy else { return }
        let comparable = Self.contentComparableSnapshot(snapshot)
        guard force || comparable != lastPublishedContent else { return }
        await publishSnapshot(snapshot, reason: reason, generation: generation, endpointPolicy: endpointPolicy)
    }

    private func publishSnapshot(
        _ snapshot: DisplaySnapshot,
        reason: String,
        generation: EndpointBindingGeneration,
        endpointPolicy: DeviceEndpointPolicy
    ) async {
        var diagnosticFields = ["sequence": String(snapshot.sequence),
                                "generation": String(describing: generation)]
        for (index, metric) in ((snapshot.taskBoard?.tokenMetrics ?? snapshot.tokenMetrics)?.providers ?? []).prefix(2).enumerated() {
            diagnosticFields["slot_\(index)"] = "\(metric.provider.rawValue):\(metric.billingKind.rawValue)"
            diagnosticFields["primary_\(index)"] = String(metric.expandedPrimaryValue)
            diagnosticFields["secondary_\(index)"] = String(metric.expandedSecondaryValue)
        }
        quotaDiagnostic("screen.send", diagnosticFields)
        let receipt = await projectionPublisher.publish(DisplayProjectionEnvelope(
            target: DeviceEndpointStore.primaryScreenEndpointID,
            bindingGeneration: generation,
            snapshot: snapshot
        ))
        guard screenEndpointPolicy == endpointPolicy else { return }
        diagnosticFields["receipt"] = String(describing: receipt)
        quotaDiagnostic("screen.receipt", diagnosticFields)
        switch receipt {
        case .submitted:
            logHandler(
                "submitted display snapshot reason=\(reason) sequence=\(snapshot.sequence)",
                .debug
            )
        case .unchanged, .superseded:
            break
        // The endpoint has no screen to refresh (a simulated device whose build lacks the firmware rendering library): the link is fine and is not counted as a send failure.
        case .screenUnavailable:
            break
        case .rejected, .unavailable:
            consecutiveTransportFailures += 1
            logHandler(
                "failed to send display snapshot reason=\(reason) receipt=\(String(describing: receipt)) failureCount=\(consecutiveTransportFailures)",
                .error
            )
        }
    }

    /// The device's commit result for a sent snapshot. Content that has been committed counts as shown on the device: it updates the send dedup baseline and registers interaction bindings.
    private func handleProjectionCommit(_ commit: DisplayProjectionCommit) {
        switch commit {
        case .applied(_, let snapshot):
            guard snapshot.taskBoard != nil else { return }
            storedLastAppliedSequence = snapshot.sequence
            lastPublishedContent = Self.contentComparableSnapshot(snapshot)
            recordPublishedTaskBindings(snapshot)
            storedLastSentAt = Date()
            consecutiveTransportFailures = 0
            logHandler("device applied display snapshot sequence=\(snapshot.sequence)", .debug)
        case .rejected(let sequence, let reason):
            consecutiveTransportFailures += 1
            logHandler(
                "device rejected display snapshot sequence=\(sequence) reason=\(reason) failureCount=\(consecutiveTransportFailures)",
                .error
            )
        }
    }

    private func recordPublishedTaskBindings(_ snapshot: DisplaySnapshot) {
        var voiceTargets: [UInt64: VoiceTarget] = [:]
        let grouped = Dictionary(grouping: snapshot.taskBoard?.cards ?? [], by: { TaskCardInteractionIdentifiers.taskID(for: $0.id) })
        for (taskID, cards) in grouped where cards.count == 1 {
            let matches = agentMonitorSnapshot.presences.values.filter { AgentMonitorDisplayProjection.cardID(for: $0.id) == cards[0].id }
            guard matches.count == 1, let presence = matches.first else { continue }
            if presence.id.product != .codex {
                voiceTargets[taskID] = .focusedInput
            } else if case .application(.codexThread(let id)) = presence.jumpAnchor {
                voiceTargets[taskID] = .codexConversation(id: id)
            } else {
                voiceTargets[taskID] = .unresolvedDetail
            }
        }
        voiceTargetResolver.record(voiceTargets)

        publishedInteractionBindings.record(snapshot.taskBoard)
        if tutorialBoard != nil, snapshot.taskBoard == tutorialBoard, snapshot.sequence >= tutorialMinimumSequence {
            // applied has confirmed the current binding's state; content dedup produces no new frame or new sequence ACK.
            appliedTutorialSequence = snapshot.sequence
            if tutorialBoardAcknowledged { tutorial?.acknowledgePracticeBoard() }
        }
        if publishedInteractionBindings.interactionsByTaskID.keys.contains(where: {
            publishedInteractionBindings.hasSelectableWaitingOptions(forTaskID: $0)
                && hostSessionHandoff.scrollAnchor(taskID: $0, requireCompleted: false) != nil
        }) {
            hostScroll?.cancel()
        }
    }

    static func staleTokenMetricsSnapshot(from snapshot: TokenMetricsSnapshot) -> TokenMetricsSnapshot {
        var snapshot = snapshot
        snapshot.providers = snapshot.providers.map { provider in
            var provider = provider
            provider.isStale = true
            provider.usesFallback = true
            return provider
        }
        return snapshot
    }

    private func handleConnectionState(_ state: ScreenConnectionState) {
        let wasReady = screenEndpointPolicy.isReady
        let previousGeneration = screenEndpointPolicy.expectedBindingGeneration
        let ingestion = endpointStore.ingestScreenConnectionState(state)
        guard ingestion.accepted else { return }
        let endpointPolicy = DeviceEndpointPolicy(
            registry: endpointStore.endpointRegistry,
            expectedBindingGeneration: state.bindingGeneration
        )
        screenEndpointPolicy = endpointPolicy
        if previousGeneration != endpointPolicy.expectedBindingGeneration || !endpointPolicy.isReady {
            appliedTutorialSequence = nil
            tutorial?.invalidateDeviceNavigation()
            tutorial?.setReady(false)
        }
        if !endpointPolicy.isReady {
            readyCompletionAfter = .distantFuture
        } else if !wasReady || previousGeneration != endpointPolicy.expectedBindingGeneration
                    || readyCompletionAfter == .distantFuture {
            readyCompletionAfter = state.updatedAt
        }
        if previousGeneration != endpointPolicy.expectedBindingGeneration || state.phase != .ready {
            keymapGate?.reset()
            inputRouter.reset()
        }
        if previousGeneration != endpointPolicy.expectedBindingGeneration {
            voiceInputResetHandler()
            lastPublishedContent = nil
            storedLastAppliedSequence = nil
            publishedInteractionBindings.removeAll()
            voiceTargetResolver.reset()
            storedNavigationState = nil
            questionWorkflow.reset()
            screenOtherRound = nil
            hostScroll?.resetSession()
            hostSessionHandoff.reset()
        }
        storedConnectionState = ScreenConnectionState(
            phase: Self.presentationPhase(for: ingestion.currentEndpoint.status),
            deviceInfo: state.deviceInfo,
            bindingGeneration: ingestion.currentEndpoint.bindingGeneration == .initial
                ? nil
                : ingestion.currentEndpoint.bindingGeneration,
            reason: state.reason,
            updatedAt: state.updatedAt
        )
        if !endpointPolicy.isReady {
            if previousGeneration == endpointPolicy.expectedBindingGeneration {
                voiceInputResetHandler()
            }
            hostScroll?.cancel()
            hostSessionHandoff.reset()
        }
        commitPresentationSnapshot()
        if endpointPolicy.isReady,
           previousGeneration != endpointPolicy.expectedBindingGeneration || !wasReady {
            rebuildSnapshot(reason: "connection-ready", forceSend: true)
        }
        let level: LogLevel = state.phase == .failed ? .error : .debug
        logHandler(
            "transport connection state changed phase=\(state.phase.rawValue) reason=\(state.reason ?? "") transport=\(state.deviceInfo?.transportKind.rawValue ?? "unknown")",
            level
        )
    }

    static func presentationPhase(for status: DeviceEndpointStatus) -> ScreenConnectionPhase {
        switch status {
        case .disconnected: .disconnected
        case .connecting: .connecting
        case .ready: .ready
        case .degraded: .degraded
        case .failed: .failed
        }
    }

    /// The first joystick direction after input state is invalidated comes from the re-established input source.
    private var inputSourceWasInvalidated = false

    private func handleInboundObservation(_ observation: ScreenInboundObservation) {
        // Navigation is an ordinary device observation, admitted through the
        // same binding gate as status and input. Voice policy only consumes it;
        // it must not introduce a second navigation subscriber or state owner.
        guard Self.acceptsInboundObservation(observation, policy: screenEndpointPolicy) else { return }
        switch observation.event {
        case .txBattery(let battery):
            txBatteryHandler(battery, observation.bindingGeneration)
        case .navigationState(let state):
            let previous = storedNavigationState
            let pageChanged = previous?.page != state.page || previous?.detailTaskID != state.detailTaskID
            if pageChanged {
                logHandler(
                    "Screen navigation page=\(state.page.name) task=\(state.detailTaskID) "
                        + "snapshot=\(state.viewedSnapshotNumber)",
                    .info
                )
            }
            storedNavigationState = state
            if pageChanged {
                markDetailViewedOnDevice(state)
                noteDeviceInput()
                // The device cancels scrolling on a page change or detail-task change and sends no separate input state; the host session's scrolling stops here.
                hostScroll?.cancel()
            }
            tutorial?.navigation(state)
            _ = hostSessionHandoff.observeNavigation(state)
        case .physicalInput(let input):
            logHandler("Screen physical input kind=\(input.kind.rawValue) seq=\(input.sequence)", .info)
            noteDeviceInput()
            // The onboarding tutorial has its own key semantics and does not go through the user mapping.
            if let keymapGate, tutorial == nil {
                keymapGate.handle(input)
            } else {
                inputRouter.handle(input)
            }
        case .joystickDirection(let change):
            noteDeviceInput()
            let input: PhysicalControlEventKind? = switch change.direction {
            case .up: .switchBoardPrevious
            case .down: .switchBoardNext
            case .center, .left, .right: nil
            }
            _ = applyTutorialJoystickDirection(
                input,
                transportBindingGeneration: observation.bindingGeneration,
                sourceChanged: inputSourceWasInvalidated
            )
            inputSourceWasInvalidated = false
        case .hostScroll(let directive):
            if let tutorial {
                if let target = directive.target {
                    logHandler("tutorial host scroll step=\(tutorial.snapshot.step) ready=\(tutorial.snapshot.ready) boardAcknowledged=\(tutorialBoardAcknowledged) task=\(target.taskID) snapshot=\(target.snapshotNumber)", .info)
                    guard tutorialBoardAcknowledged,
                          target.snapshotNumber >= tutorialMinimumSequence,
                          publishedInteractionBindings.binding(forTaskID: target.taskID)?.kind == .hostHandoff else { return }
                }
                tutorial.hostScroll(directive)
                return // Tutorial scrolling never moves an external application's conversation.
            }
            guard let target = directive.target else {
                hostScroll?.receive(directive, anchor: nil)
                return
            }
            // A task with optional questions has the device scroll the options itself and does not drive the host session.
            if publishedInteractionBindings.hasSelectableWaitingOptions(forTaskID: target.taskID) {
                hostScroll?.cancel()
                return
            }
            hostScroll?.receive(directive, anchor: hostSessionHandoff.scrollAnchor(
                taskID: target.taskID, requireCompleted: false
            ))
        case .inputStateInvalidated:
            // Not a user release: a held recording, key gesture, and host scrolling are all wound up as interrupted.
            screenOtherRound = nil
            voiceInputResetHandler()
            keymapGate?.reset()
            inputRouter.reset()
            hostScroll?.cancel()
            inputSourceWasInvalidated = true
        case .sourceSwitchRequested:
            // KEY4 is the host's display source switch key, consumed by the screen display service; it is not a screen business input.
            break
        case .semanticInteraction(let action):
            handleSemanticInteraction(action, bindingGeneration: observation.bindingGeneration)
        }
    }

    /// `bindingGeneration` is the connection generation that received this action, and the open result is returned to the device by it.
    private func handleSemanticInteraction(
        _ action: ScreenSemanticInteractionAction, bindingGeneration: EndpointBindingGeneration?
    ) {
        if action.kind == .returnHostSession {
            handleSemanticInteraction(action, rendered: nil, bindingGeneration: nil)
            return
        }
        guard let renderedInteraction = publishedInteractionBindings.binding(forTaskID: action.taskID) else {
            logHandler(
                "rejected Screen interaction: no published task binding kind=\(String(describing: action.kind)) task=\(action.taskID) sequence=\(action.snapshotSequence)",
                .warning
            )
            reportActionOutcome(action, .failed, bindingGeneration: bindingGeneration)
            return
        }
        handleSemanticInteraction(action, rendered: renderedInteraction, bindingGeneration: bindingGeneration)
    }

    private func handleSemanticInteraction(
        _ action: ScreenSemanticInteractionAction,
        rendered: TaskCardInteractionSnapshot?,
        bindingGeneration: EndpointBindingGeneration?
    ) {
        if action.kind == .returnHostSession {
            if tutorial != nil { return }
            if hostSessionHandoff.requestReturn(action) {
                hostScroll?.cancel()
            }
            return
        }
        guard let renderedInteraction = rendered else { return }
        if let tutorial {
            guard tutorialBoardAcknowledged,
                  action.snapshotSequence >= tutorialMinimumSequence else { return }
            guard Self.tutorialInteractionMatches(action, rendered: renderedInteraction) else { return }
            switch action.kind {
            case .submitWaitingOption:
                guard let normalized = Self.tutorialSelectionAction(
                    action, rendered: renderedInteraction) else {
                    reportActionOutcome(action, .failed, bindingGeneration: bindingGeneration)
                    return
                }
                if !tutorial.semantic(normalized) {
                    reportActionOutcome(action, .failed, bindingGeneration: bindingGeneration)
                }
            case .openHostSession:
                // Only after the open succeeds does the device hand the joystick to the host; on failure it returns 0.
                reportActionOutcome(
                    action,
                    tutorial.semantic(action) ? .succeeded : .failed,
                    bindingGeneration: bindingGeneration)
            case .previousQuestion, .returnHostSession:
                break
            }
            return
        }
        switch action.kind {
        case .submitWaitingOption:
            guard renderedInteraction.kind == .waiting,
                  renderedInteraction.waitingID == action.waitingID else {
                reportRejection(action, "rejected Screen waiting option: not present in rendered snapshot",
                                bindingGeneration: bindingGeneration)
                return
            }
            // The simulated screen's "back to previous question" arrives as a navigation option and is normalized into the same action at the entry.
            if action.optionKind == .navigationBack,
               renderedInteraction.options.contains(where: {
                   $0.id == action.optionID && $0.kind == .navigationBack
               }) {
                performQuestionMutation(
                    questionWorkflow.handlePreviousQuestion(
                        taskID: action.taskID,
                        waitingID: action.waitingID,
                        renderedInteraction: renderedInteraction,
                        snapshot: agentMonitorSnapshot,
                        previousOrder: storedLastSnapshot?.taskBoard?.cards.map(\.id) ?? []
                    ),
                    action: action,
                    bindingGeneration: bindingGeneration
                )
                return
            }
            guard let selection = Self.selection(from: action, rendered: renderedInteraction) else {
                reportRejection(action, "rejected Screen waiting option: selection does not match the question",
                                bindingGeneration: bindingGeneration)
                return
            }
            guard questionResponsePort != nil else {
                reportRejection(action, "rejected Screen waiting option: question write-back is unavailable",
                                bindingGeneration: bindingGeneration)
                return
            }
            performQuestionMutation(
                questionWorkflow.handleWaitingSelection(
                    taskID: action.taskID,
                    waitingID: action.waitingID,
                    selection: selection,
                    dictationRound: action.dictationRound,
                    renderedInteraction: renderedInteraction,
                    snapshot: agentMonitorSnapshot,
                    previousOrder: storedLastSnapshot?.taskBoard?.cards.map(\.id) ?? []
                ),
                action: action,
                bindingGeneration: bindingGeneration
            )
        case .previousQuestion:
            guard renderedInteraction.kind == .waiting,
                  renderedInteraction.waitingID == action.waitingID else {
                reportRejection(action, "rejected Screen question back: not present in rendered snapshot",
                                bindingGeneration: bindingGeneration)
                return
            }
            performQuestionMutation(
                questionWorkflow.handlePreviousQuestion(
                    taskID: action.taskID,
                    waitingID: action.waitingID,
                    renderedInteraction: renderedInteraction,
                    snapshot: agentMonitorSnapshot,
                    previousOrder: storedLastSnapshot?.taskBoard?.cards.map(\.id) ?? []
                ),
                action: action,
                bindingGeneration: bindingGeneration
            )
        case .openHostSession:
            // Opening the Mac input box for a given question also jumps to the session; the question number is only used to prove that the card the device saw is still the current card.
            guard renderedInteraction.kind == .hostHandoff,
                  action.waitingID == 0 || action.waitingID == renderedInteraction.waitingID,
                  questionWorkflow.currentInteraction(
                    forTaskID: action.taskID,
                    snapshot: agentMonitorSnapshot,
                    previousOrder: storedLastSnapshot?.taskBoard?.cards.map(\.id) ?? []
                  ) == renderedInteraction,
                  hostSessionHandoff.canOpen,
                  let anchor = AgentMonitorDisplayProjection.jumpAnchor(
                    forTaskID: action.taskID,
                    in: agentMonitorSnapshot
                  ) else {
                reportRejection(action, "rejected Screen host-session action: no unique current jump anchor",
                                bindingGeneration: bindingGeneration)
                return
            }
            hostScroll?.cancel()
            hostSessionHandoff.open(
                action: action, anchor: anchor, bindingGeneration: bindingGeneration)
        case .returnHostSession:
            assertionFailure("Host-session return must bypass rendered snapshot validation")
        }
    }

    /// The device's checkbox bitmap is resolved into stable option IDs by the send order of the published answer options; the simulated screen gives stable IDs directly.
    /// Returns nil when the bitmap is zero or references a position beyond the option count.
    static func selection(
        from action: ScreenSemanticInteractionAction,
        rendered: TaskCardInteractionSnapshot
    ) -> Set<UInt64>? {
        let answerOptions = rendered.options.filter { $0.kind != .navigationBack }
        if let bitmap = action.choices {
            guard bitmap != 0 else { return nil }
            let allowedBits: UInt8 = answerOptions.count >= 8
                ? .max
                : (1 << UInt8(answerOptions.count)) - 1
            guard bitmap & ~allowedBits == 0 else { return nil }
            var selected: Set<UInt64> = []
            for (index, option) in answerOptions.enumerated() where bitmap & (1 << UInt8(index)) != 0 {
                selected.insert(option.id)
            }
            return selected.isEmpty ? nil : selected
        }
        guard action.optionID != 0,
              answerOptions.contains(where: { $0.id == action.optionID }) else { return nil }
        return [action.optionID]
    }

    private func performQuestionMutation(
        _ result: ScreenQuestionWorkflow.Result,
        action: ScreenSemanticInteractionAction,
        bindingGeneration: EndpointBindingGeneration?
    ) {
        switch result {
        case .rejected(let message):
            reportRejection(action, message, bindingGeneration: bindingGeneration)
        case .staleDictationRound(let message):
            logHandler(message, .warning)
            reportActionOutcome(action, .staleDictationRound, bindingGeneration: bindingGeneration)
        case .mutated(let mutation):
            scheduleSnapshotRebuild(reason: mutation.rebuildReason, forceSend: true)
            if let message = mutation.message {
                logHandler(message, mutation.level)
            }
            guard let submission = mutation.submission,
                  let questionResponsePort else { return }
            Task {
                do {
                    try await questionResponsePort.submit(submission.value)
                    logHandler("submitted Screen question response", .info)
                } catch {
                    if self.questionWorkflow.releaseSubmission(
                        cardID: submission.cardID,
                        request: submission.request
                    ) {
                        self.scheduleSnapshotRebuild(
                            reason: "screen-question-submit-failed",
                            forceSend: true
                        )
                    }
                    self.reportActionOutcome(action, .failed, bindingGeneration: bindingGeneration)
                    logHandler("failed to submit Screen question response: \(error)", .warning)
                }
            }
        }
    }

    private func reportRejection(
        _ action: ScreenSemanticInteractionAction,
        _ message: String,
        bindingGeneration: EndpointBindingGeneration?
    ) {
        logHandler(message, .warning)
        reportActionOutcome(action, .failed, bindingGeneration: bindingGeneration)
    }

    /// An action from the device wants a result: a successful answer is presented by the snapshot, and only explicit failures, round invalidation, and open results reply with `0x28`.
    /// Actions from the simulated screen have no operation number and get no reply.
    private func reportActionOutcome(
        _ action: ScreenSemanticInteractionAction,
        _ outcome: USBUserActionResult.Outcome,
        bindingGeneration: EndpointBindingGeneration?
    ) {
        guard let kind = Self.usbActionKind(for: action.kind) else { return }
        Self.sendOutcome(
            kind,
            operationNumber: action.operationNumber,
            taskID: action.taskID,
            outcome: outcome,
            bindingGeneration: bindingGeneration,
            transport: transport,
            log: logHandler
        )
    }

    private static func usbActionKind(
        for kind: ScreenSemanticInteractionActionKind
    ) -> USBUserAction.Kind? {
        switch kind {
        case .submitWaitingOption: .submitWaitingOption
        case .previousQuestion: .previousQuestion
        case .openHostSession: .openHostSession
        case .returnHostSession: nil
        }
    }

    /// The operation result goes back to the device via address 1, and the device hands the joystick to the host only after receiving success. Actions from the simulated screen have no operation number and get no reply.
    private static func sendOutcome(
        _ kind: USBUserAction.Kind,
        operationNumber: UInt32,
        taskID: UInt64,
        outcome: USBUserActionResult.Outcome,
        bindingGeneration: EndpointBindingGeneration?,
        transport: any ScreenUserActionResultPort,
        log: @escaping @Sendable (String, LogLevel) -> Void
    ) {
        guard operationNumber != 0, let bindingGeneration else { return }
        let result = USBUserActionResult(
            kind: kind, operationNumber: operationNumber, taskID: taskID, outcome: outcome)
        Task {
            do {
                try await transport.sendUserActionResult(result, expectedGeneration: bindingGeneration)
            } catch {
                log("failed to report Screen action outcome: \(error)", .warning)
            }
        }
    }

    /// The device presses KEY1 on the Other row: the candidate must land on a currently published answerable question, and a round is then opened with `.screenOther`.
    /// The round-open confirmation writes `0x29` state 2 first; the terminal state waits for it to finish before being written, and on failure the original draft on the device is kept.
    public func beginScreenOtherDictation(_ candidate: USBInputReport.OtherCandidate) {
        guard screenOtherRound == nil else {
            logHandler("ignored Screen Other candidate: a round is already active", .warning)
            return
        }
        guard let port = screenOtherDictation,
              let generation = screenEndpointPolicy.expectedBindingGeneration,
              let taskID = screenOtherTaskID(for: candidate) else {
            logHandler("rejected Screen Other candidate: not on the current published question", .warning)
            return
        }
        screenOtherRound = ScreenOtherRound(
            candidate: candidate, taskID: taskID, generation: generation)
        do {
            let start = try port.beginScreenOtherDictation { [weak self] completion in
                self?.finishScreenOtherDictation(candidate, completion: completion)
            }
            switch start {
            case .started:
                sendScreenOtherResult(
                    candidate, taskID: taskID, status: .captureStarted, text: nil,
                    generation: generation)
            case .stoppedPrevious:
                // This press only stopped the old recording and does not confirm a new candidate.
                screenOtherRound = nil
            }
        } catch {
            screenOtherRound = nil
            logHandler("Screen Other dictation failed to start: \(error)", .warning)
            sendScreenOtherResult(
                candidate, taskID: taskID, status: .failed, text: nil, generation: generation)
        }
    }

    /// The candidate must land on an answerable question of some published card and point to the Other option.
    private func screenOtherTaskID(for candidate: USBInputReport.OtherCandidate) -> UInt64? {
        let matches = agentMonitorSnapshot.presences.values.compactMap { presence -> UInt64? in
            guard presence.currentMainTurn != nil else { return nil }
            let taskID = TaskCardInteractionIdentifiers.taskID(
                for: AgentMonitorDisplayProjection.cardID(for: presence.id))
            guard let binding = publishedInteractionBindings.binding(forTaskID: taskID),
                  binding.kind == .waiting,
                  binding.waitingID == candidate.waitingID,
                  binding.options.contains(where: {
                      $0.id == candidate.optionID && $0.kind == .other
                  }) else { return nil }
            return taskID
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func finishScreenOtherDictation(
        _ candidate: USBInputReport.OtherCandidate,
        completion: VoiceSessionCompletion
    ) {
        guard let round = screenOtherRound, round.candidate == candidate else { return }
        screenOtherRound = nil
        guard case .deliveredToScreen(let result) = completion.kind else {
            sendScreenOtherResult(
                candidate, taskID: round.taskID, status: .failed, text: nil,
                generation: round.generation, awaiting: round.startSend)
            return
        }
        let text = result.original
        let byteCount = text.utf8.count
        guard (1...USBOtherDictationResult.maximumTextBytes).contains(byteCount) else {
            logHandler(
                "Screen Other answer is \(byteCount) bytes; the device limit is \(USBOtherDictationResult.maximumTextBytes)",
                .warning)
            sendScreenOtherResult(
                candidate, taskID: round.taskID, status: .failed, text: nil,
                generation: round.generation, awaiting: round.startSend)
            return
        }
        guard screenOtherTaskID(for: candidate) != nil,
              questionWorkflow.stageOtherDictation(
                  taskID: round.taskID,
                  waitingID: candidate.waitingID,
                  optionID: candidate.optionID,
                  round: candidate.round,
                  text: text,
                  snapshot: agentMonitorSnapshot) else {
            logHandler("dropped Screen Other answer: the question moved on", .warning)
            return
        }
        sendScreenOtherResult(
            candidate, taskID: round.taskID, status: .finalText, text: text,
            generation: round.generation, awaiting: round.startSend)
    }

    /// `0x29` belongs only to the connection generation at which the candidate arrived; within the same round the round-open confirmation is written first, and the terminal state waits for it to finish.
    private func sendScreenOtherResult(
        _ candidate: USBInputReport.OtherCandidate,
        taskID: UInt64,
        status: USBOtherDictationResult.Status,
        text: String?,
        generation: EndpointBindingGeneration,
        awaiting pending: Task<Void, Never>? = nil
    ) {
        let result = USBOtherDictationResult(
            taskID: taskID, waitingID: candidate.waitingID, optionID: candidate.optionID,
            round: candidate.round, status: status, text: text)
        let transport = transport
        let log = logHandler
        let task = Task {
            await pending?.value
            do {
                try await transport.sendOtherDictationResult(result, expectedGeneration: generation)
            } catch {
                log("failed to report Screen Other dictation: \(error)", .warning)
            }
        }
        if status == .captureStarted {
            screenOtherRound?.startSend = task
        }
    }

    static func acceptsInboundObservation(
        _ observation: ScreenInboundObservation,
        policy: DeviceEndpointPolicy
    ) -> Bool {
        policy.expectedBindingGeneration == observation.bindingGeneration
            && policy.endpoint?.bindingGeneration == observation.bindingGeneration
            && policy.status != .disconnected
            && policy.status != .failed
    }
}
