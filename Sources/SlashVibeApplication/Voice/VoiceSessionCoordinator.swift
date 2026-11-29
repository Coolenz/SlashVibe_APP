import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Master controller of the recording input pipeline: hardware events → session runner, single snapshot publication + an independent audio level stream.
@MainActor
public final class VoiceSessionCoordinator: ObservableObject {
    private static let audioLevelWindowSize = 24
    private static let audioLevelUIUpdateMinimumInterval: TimeInterval = 0.05

    /// Single session snapshot (one user-visible mutation → one commit).
    @Published public private(set) var snapshot: VoiceSessionSnapshot = .idle
    /// Audio level is a high-frequency continuous signal, independent of the state snapshot (consumed by overlay animation, not part of the snapshot).
    @Published public private(set) var audioLevelWindow: [AudioLevelSample] = []

    private let hardwareSource: any HardwareEventSource
    private let audioInputSource: any AudioInputSource
    private let speechSessionStarter: any SpeechSessionStarter
    private let capabilitiesProvider: any SpeechCapabilitiesSource
    private let transcriptPublisher: any TranscriptPublishPort
    private let transcriptTargetCapturer: (any TranscriptTargetCapturePort)?
    private let sceneEnvironmentCapturer: (any SceneEnvironmentSource)?
    private let screenLineCapturer: (any HostScreenLineSource)?
    private let sceneClassifier: any SceneClassifier
    private let settingsProvider: @Sendable () -> VoiceInputSettings
    private let hotWordsProvider: @Sendable () async -> [String]
    private let sleepClock: any SleepClock
    private let minimumRecordingDuration: Duration
    private let windowSwitcher: (any WindowSwitchPort)?
    private let returnKeyHandler: @Sendable () -> Void
    private let stopSessionHandler: @Sendable () -> Void
    private var undoInputInterceptor: (@MainActor () -> Bool)?
    private let undoTextInputHandler: @Sendable () -> Void
    private let usageStatsStore: any UsageStatsStore
    private let logHandler: @Sendable (String, LogLevel) -> Void
    private let audioRecorder: (any DictationAudioRecorder)?
    /// Delivery port for device alert sounds; nil when the host has no device to notify.
    private let recordingCue: (any DictationRecordingCuePort)?
    /// Class-A preflight dependencies: network interface state (resident monitor) and whether local credentials are held; nil = no preflight.
    private let networkInterfaceStatus: (any NetworkInterfaceStatusSource)?
    private let authTokenProvider: (any AuthTokenSource)?
    public var tutorialCompletionHandler: (@MainActor (VoiceSessionCompletion) -> Void)? {
        didSet { runner.isTutorial = tutorialCompletionHandler != nil }
    }

    private let historyRecorder: (any DictationSessionRecorder)?

    private lazy var runner: VoiceCaptureSessionRunner = {
        // @Sendable closures cannot capture self directly; logHandler has been copied beforehand
        let logHandler = self.logHandler
        return VoiceCaptureSessionRunner(
            audioInputSource: audioInputSource,
            speechSessionStarter: speechSessionStarter,
            capabilitiesProvider: capabilitiesProvider,
            transcriptPublisher: transcriptPublisher,
            transcriptTargetCapturer: transcriptTargetCapturer,
            settingsProvider: settingsProvider,
            hotWordsProvider: hotWordsProvider,
            sceneEnvironmentCapturer: sceneEnvironmentCapturer,
            screenLineCapturer: screenLineCapturer,
            sceneClassifier: sceneClassifier,
            sleepClock: sleepClock,
            minimumRecordingDuration: minimumRecordingDuration,
            logHandler: logHandler,
            audioRecorder: audioRecorder,
            networkInterfaceStatus: networkInterfaceStatus,
            authTokenProvider: authTokenProvider,
            recordingCue: recordingCue,
            delegate: self
        )
    }()

    private var hardwareEventTask: Task<Void, Never>?
    private var audioLevelTask: Task<Void, Never>?
    private var hardwareEventInterceptor: (@MainActor @Sendable (HardwareEvent) -> Bool)?
    private var lastAudioLevelPublishAt: Date = .distantPast
    /// Gate switch: when false, hardware events are not routed and levels do not enter the window.
    /// The event source is an `AsyncStream` (cancelling terminates it permanently), so the consumer task is resident and start/stop only toggles this switch.
    private var isEventRoutingEnabled = false
    private let completionSubject = PassthroughSubject<VoiceSessionCompletion, Never>()
    private let usageDidPersistSubject = PassthroughSubject<Void, Never>()

    public var usageDidPersistPublisher: AnyPublisher<Void, Never> {
        usageDidPersistSubject.eraseToAnyPublisher()
    }
    private var ownedCapture: OwnedCapture?
    private var foregroundOperations = 0
    private var foregroundSessionInFlight = false

    /// Includes queued starts before the first preparing snapshot is published.
    public var isBusyForDeviceMaintenance: Bool {
        ownedCapture != nil || foregroundOperations != 0 || foregroundSessionInFlight ||
            (runner.hasActiveSession && snapshot.state != .failed)
    }

    private final class OwnedCapture {
        let id = UUID()
        let source: HardwareSourceKind
        let delivery: VoiceCaptureDelivery
        let completion: @MainActor (VoiceSessionCompletion) -> Void
        var started = false
        var pending: [CaptureCommand] = []

        init(
            source: HardwareSourceKind,
            delivery: VoiceCaptureDelivery,
            completion: @escaping @MainActor (VoiceSessionCompletion) -> Void
        ) {
            self.source = source
            self.delivery = delivery
            self.completion = completion
        }
    }

    private enum CaptureCommand: Equatable { case press, release, end, cancel, interrupt }

    public init(
        hardwareSource: any HardwareEventSource,
        audioInputSource: any AudioInputSource,
        speechSessionStarter: any SpeechSessionStarter,
        capabilitiesProvider: any SpeechCapabilitiesSource,
        transcriptPublisher: any TranscriptPublishPort,
        transcriptTargetCapturer: (any TranscriptTargetCapturePort)? = nil,
        settingsProvider: @escaping @Sendable () -> VoiceInputSettings,
        hotWordsProvider: @escaping @Sendable () async -> [String] = { [] },
        sceneEnvironmentCapturer: (any SceneEnvironmentSource)? = nil,
        screenLineCapturer: (any HostScreenLineSource)? = nil,
        sceneClassifier: any SceneClassifier,
        windowSwitcher: (any WindowSwitchPort)? = nil,
        returnKeyHandler: (@Sendable () -> Void)? = nil,
        undoTextInputHandler: (@Sendable () -> Void)? = nil,
        stopSessionHandler: @escaping @Sendable () -> Void = {},
        logHandler: (@Sendable (String, LogLevel) -> Void)? = nil,
        usageStatsStore: any UsageStatsStore,
        audioRecorder: (any DictationAudioRecorder)? = nil,
        historyRecorder: (any DictationSessionRecorder)? = nil,
        networkInterfaceStatus: (any NetworkInterfaceStatusSource)? = nil,
        authTokenProvider: (any AuthTokenSource)? = nil,
        recordingCue: (any DictationRecordingCuePort)? = nil,
        sleepClock: any SleepClock = ContinuousSleepClock(),
        minimumRecordingDuration: Duration = .milliseconds(500)
    ) {
        self.hardwareSource = hardwareSource
        self.audioInputSource = audioInputSource
        self.speechSessionStarter = speechSessionStarter
        self.capabilitiesProvider = capabilitiesProvider
        self.transcriptPublisher = transcriptPublisher
        self.transcriptTargetCapturer = transcriptTargetCapturer
        self.sceneEnvironmentCapturer = sceneEnvironmentCapturer
        self.screenLineCapturer = screenLineCapturer
        self.sceneClassifier = sceneClassifier
        self.settingsProvider = settingsProvider
        self.hotWordsProvider = hotWordsProvider
        self.sleepClock = sleepClock
        self.minimumRecordingDuration = minimumRecordingDuration
        self.windowSwitcher = windowSwitcher
        self.returnKeyHandler = returnKeyHandler ?? {}
        self.stopSessionHandler = stopSessionHandler
        self.undoTextInputHandler = undoTextInputHandler ?? {}
        self.logHandler = logHandler ?? { _, _ in }
        self.usageStatsStore = usageStatsStore
        self.audioRecorder = audioRecorder
        self.historyRecorder = historyRecorder
        self.networkInterfaceStatus = networkInterfaceStatus
        self.authTokenProvider = authTokenProvider
        self.recordingCue = recordingCue
    }

    /// Subscribes to hardware events + audio levels (called when the gate activates / on lazy activation for trial speaking).
    ///
    /// The consumer task stays resident in-process: the underlying event source is an `AsyncStream`; once the consumer task is cancelled,
    /// the stream terminates permanently, and the task rebuilt by a later `start()` only ever reads an empty stream (the root cause of
    /// hotkeys failing after sign-out/sign-in or after onboarding trial speaking → formal activation). Start/stop semantics are carried by `isEventRoutingEnabled`.
    public func start() {
        guard !isEventRoutingEnabled else { return }
        isEventRoutingEnabled = true
        if hardwareEventTask == nil {
            hardwareEventTask = Task { [weak self] in
                guard let self else { return }
                for await event in self.hardwareSource.events {
                    // The gate is decided on the consumer side: the event stream is consumed continuously, and events during deactivation are simply dropped.
                    guard self.isEventRoutingEnabled else { continue }
                    self.routeHardwareEvent(event)
                }
            }
        }
        if audioLevelTask == nil {
            audioLevelTask = Task { [weak self] in
                guard let self else { return }
                for await level in self.audioInputSource.audioLevels {
                    self.recordAudioLevel(level)
                }
            }
        }
    }

    /// Gate deactivation (sign-out / onboarding incomplete / trial speaking wrap-up): stop routing hardware events and audio levels.
    /// An in-progress session is wrapped up by the caller first via `cancelCaptureFromOverlay()`.
    public func stop() {
        guard isEventRoutingEnabled else { return }
        isEventRoutingEnabled = false
        audioLevelWindow = []
    }

    /// Hardware event routing (the embedded display interceptor goes first; tests may call it directly).
    /// Events that went through the consumer loop during gate deactivation were already dropped on the loop side; direct callers (tests) are not bound by the gate.
    public func routeHardwareEvent(_ event: HardwareEvent) {
        if let hardwareEventInterceptor, hardwareEventInterceptor(event) {
            return
        }

        guard ownedCapture == nil else { return }

        guard let intent = mapHardwareIntent(from: event) else { return }
        switch intent {
        case .startVoiceCapture(let source):
            foregroundSessionInFlight = true
            // A new session starts from an empty level window: with no real audio yet the waveform stays empty, to avoid leftover waveform from the previous session
            audioLevelWindow = []
            enqueueForeground { await $0.handleKeyDown(source: source) }
        case .stopVoiceCapture:
            enqueueForeground { await $0.handleKeyUp() }
        case .confirmVoiceInput:
            if runner.hasActiveSession {
                enqueueForeground { await $0.requestEnd() }
            } else {
                returnKeyHandler()
            }
        case .cancelVoiceInput:
            if runner.hasActiveSession {
                enqueueForeground { await $0.cancel() }
            } else {
                stopSessionHandler()
            }
        case .switchWindow(let direction, _):
            if let windowSwitcher {
                Task { _ = await windowSwitcher.switchWindow(direction: direction) }
            }
        case .pressReturnKey:
            returnKeyHandler()
        case .none:
            break
        }
    }

    public func cancelCaptureAndWait() async {
        await runner.cancel()
    }

    private func enqueueForeground(_ operation: @escaping @MainActor (VoiceCaptureSessionRunner) async -> Void) {
        foregroundOperations += 1
        Task {
            defer { foregroundOperations -= 1 }
            guard ownedCapture == nil else { return }
            await operation(runner)
        }
    }

    /// overlay ✓: end the current recording (shared by hold finish / tap finish).
    public func finalizeCaptureFromOverlay() {
        if let capture = ownedCapture {
            endCapture(id: capture.id)
            return
        }
        Task { await runner.requestEnd() }
    }

    /// overlay × / button 2: cancel and discard.
    public func cancelCaptureFromOverlay() {
        if let capture = ownedCapture {
            cancelCapture(id: capture.id)
            return
        }
        Task { await runner.cancel() }
    }

    /// The embedded display consumes hardware events first (returns true if consumed).
    public func setHardwareEventInterceptor(
        _ interceptor: (@MainActor @Sendable (HardwareEvent) -> Bool)?
    ) {
        hardwareEventInterceptor = interceptor
    }

    public func setUndoInputInterceptor(_ interceptor: @escaping @MainActor () -> Bool) {
        undoInputInterceptor = interceptor
    }

    public func undoCurrentInput() {
        if undoInputInterceptor?() == true { return }
        undoTextInputHandler()
    }

    // MARK: - Hardware event → intent

    private func mapHardwareIntent(from event: HardwareEvent) -> HardwareIntent? {
        switch event.kind {
        case .pushToTalkPressed:
            return .startVoiceCapture(source: event.source)
        case .pushToTalkReleased:
            return .stopVoiceCapture(source: event.source)
        case .pressPrimary:
            return .pressReturnKey(source: event.source)
        case .pressSecondary:
            return .confirmVoiceInput(source: event.source)
        case .dismissSelected:
            return .cancelVoiceInput(source: event.source)
        case .rotaryClockwise:
            return .switchWindow(direction: .next, source: event.source)
        case .rotaryCounterClockwise:
            return .switchWindow(direction: .previous, source: event.source)
        case .switchBoardNext:
            return .switchWindow(direction: .next, source: event.source)
        case .switchBoardPrevious:
            return .switchWindow(direction: .previous, source: event.source)
        }
    }

    // MARK: - Audio level

    private func recordAudioLevel(_ level: AudioLevelSample) {
        guard isEventRoutingEnabled else { return }
        // 50ms throttle: level is a high-frequency signal, and snapshot-level UI refresh does not need the full stream.
        let now = Date()
        guard now.timeIntervalSince(lastAudioLevelPublishAt) >= Self.audioLevelUIUpdateMinimumInterval else {
            return
        }
        lastAudioLevelPublishAt = now

        audioLevelWindow.append(level)
        if audioLevelWindow.count > Self.audioLevelWindowSize {
            audioLevelWindow.removeFirst(audioLevelWindow.count - Self.audioLevelWindowSize)
        }
    }
}

extension VoiceSessionCoordinator: VoiceCaptureSessionRunnerDelegate {
    func captureRunnerDidPublish(_ snapshot: VoiceSessionSnapshot) {
        self.snapshot = snapshot
    }

    func captureRunnerDidComplete(_ completion: VoiceSessionCompletion) {
        finishCompletion(completion, recordHistory: true)
    }

    func captureRunnerDidCompleteFailure(_ completion: VoiceSessionCompletion) async -> Bool {
        let recorder = tutorialCompletionHandler == nil && ownedCapture?.delivery != .screenOther
            ? historyRecorder
            : nil
        finishCompletion(completion, recordHistory: false)
        guard let recorder, let record = await recorder.recordSession(completion) else { return false }
        return await recorder.hasSavedRecording(record)
    }

    private func finishCompletion(_ completion: VoiceSessionCompletion, recordHistory: Bool) {
        let capture = ownedCapture
        ownedCapture = nil
        foregroundSessionInFlight = false
        if let tutorialCompletionHandler {
            tutorialCompletionHandler(completion)
            return
        }
        // The Screen's Other round only fills back to the device; it does not write local dictation records or count usage.
        let isScreenOther = capture?.delivery == .screenOther
        if !isScreenOther { recordUsage(completion) }
        if recordHistory && !isScreenOther { recordDictationHistory(completion) }
        completionSubject.send(completion)
        capture?.completion(completion)
    }

    private func recordUsage(_ completion: VoiceSessionCompletion) {
        if let result = completion.result {
            let wordCount = UsageStatsWordCounter.wordCount(in: result.polished)
            // The stats metric is speaking duration: recording duration takes priority; on the abnormal path where capture never started, fall back to settling wall-clock time.
            let duration = completion.recordingDuration ?? completion.sessionDuration
            Task {
                do {
                    try await usageStatsStore.recordVoiceSession(
                        at: Date(),
                        duration: duration,
                        wordCount: wordCount
                    )
                    usageDidPersistSubject.send(())
                } catch {
                    logHandler("voice usage persistence failed: \(error)", .warning)
                }
            }
        }
    }

    /// Local dictation record (docs/modules/VoiceInput/voice-session-state.md "failure retrieval seam"): terminal state is handed over in full; whether it is stored and in what state is decided by the history coordinator.
    private func recordDictationHistory(_ completion: VoiceSessionCompletion) {
        guard let historyRecorder else { return }
        Task {
            await historyRecorder.recordSession(completion)
        }
    }
}

extension VoiceSessionCoordinator: VoiceCapturePort {
    public var completionPublisher: AnyPublisher<VoiceSessionCompletion, Never> {
        completionSubject.eraseToAnyPublisher()
    }

    public func beginCapture(
        source: HardwareSourceKind,
        delivery: VoiceCaptureDelivery,
        completion: @escaping @MainActor (VoiceSessionCompletion) -> Void
    ) throws(VoiceCaptureStartError) -> UUID {
        guard isEventRoutingEnabled else { throw .inactive }
        guard ownedCapture == nil, foregroundOperations == 0, !foregroundSessionInFlight,
              !runner.hasActiveSession || snapshot.state == .failed else { throw .busy }
        let capture = OwnedCapture(source: source, delivery: delivery, completion: completion)
        ownedCapture = capture
        audioLevelWindow = []
        Task {
            guard ownedCapture?.id == capture.id else { return }
            guard isEventRoutingEnabled, !capture.pending.contains(.cancel), !capture.pending.contains(.interrupt) else {
                captureRunnerDidComplete(VoiceSessionCompletion(
                    kind: .cancelled, startedAt: Date(), sessionDuration: 0, audio: nil
                ))
                return
            }
            capture.started = true
            await runner.handleKeyDown(source: source, delivery: delivery)
            let pending = capture.pending
            capture.pending = []
            for command in pending {
                await performCapture(command, capture: capture)
            }
        }
        return capture.id
    }

    public func repeatCapturePress(id: UUID) { enqueueCapture(.press, id: id) }
    public func releaseCapture(id: UUID) { enqueueCapture(.release, id: id) }
    public func endCapture(id: UUID) { enqueueCapture(.end, id: id) }
    public func cancelCapture(id: UUID) { enqueueCapture(.cancel, id: id) }
    public func interruptCapture(id: UUID) { enqueueCapture(.interrupt, id: id) }

    private func enqueueCapture(_ command: CaptureCommand, id: UUID) {
        guard let capture = ownedCapture, capture.id == id else { return }
        guard capture.started else {
            capture.pending.append(command)
            return
        }
        Task { await performCapture(command, capture: capture) }
    }

    private func performCapture(_ command: CaptureCommand, capture: OwnedCapture) async {
        guard ownedCapture?.id == capture.id else { return }
        switch command {
        case .press: await runner.handleKeyDown(source: capture.source, delivery: capture.delivery)
        case .release: await runner.handleKeyUp()
        case .end: await runner.requestEnd()
        case .cancel: await runner.cancel()
        case .interrupt: await runner.interrupt()
        }
    }
}
