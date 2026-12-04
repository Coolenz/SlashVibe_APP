import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

@MainActor
protocol VoiceCaptureSessionRunnerDelegate: AnyObject {
    func captureRunnerDidPublish(_ snapshot: VoiceSessionSnapshot)
    func captureRunnerDidComplete(_ completion: VoiceSessionCompletion)
    /// True only when Records can retrieve a persisted, nonempty recording.
    func captureRunnerDidCompleteFailure(_ completion: VoiceSessionCompletion) async -> Bool
}

extension VoiceCaptureSessionRunnerDelegate {
    func captureRunnerDidCompleteFailure(_ completion: VoiceSessionCompletion) async -> Bool {
        captureRunnerDidComplete(completion)
        return false
    }
}

/// Internal events of a single-session state machine (the sole input after transitions are consolidated).
///
/// External inputs (keyDown/keyUp/overlayStop/overlayCancel) and internal async receipts
/// (permission, capture, caps, handshake, audio pump, server events, timeouts) are all normalized into this event set,
/// and `transition(from:)` uniformly handles state checks, side-effect orchestration, snapshot commit,
/// completion emission, timer cancel/start and generation advance.
enum VoiceCaptureSessionEvent {
    case keyDown(source: PhysicalControlSourceKind)
    case keyUp
    case overlayStop
    case overlayCancel

    case permissionDenied
    case captureStartFailed
    case capsLoaded
    case capsFailed(Error)
    case sessionStarted(client: any SpeechSessionClient, endRequestedBeforeReady: Bool)
    case sessionStreamMissing
    case sessionStartFailed(Error)
    case latchTimerFired
    case audioPumpEnded

    case serverFinal(text: String)
    case serverPolishDone(polished: String, changed: Bool, status: VoicePolishStatus, errorCode: String?)
    case serverError(code: String, message: String, fatal: Bool)
    case serverClosed
    case serverStreamEnded

    case maxSessionDeadline
    case settleTimeout
    case recoveryTimeout
    /// The network path stays unsatisfied during finalizing (confirmed by dead-link probing). A hint signal: only speeds up
    /// a settlement that is going to fail anyway; takes no part in any transition in the recording phase.
    case linkUnsatisfied
}

/// Source of truth of the single-session state machine (new 6 states + tap/hold latch).
///
/// Trigger semantics (capture-settlement.md "Settlement rules"):
/// - Recording always starts at key down (t0; capture goes first to avoid dropped words).
/// - Screen voice key (`.screen`): key up ≤ 400ms → tap (recording continues, the next key down ends it);
///   if still held when the 400ms timer fires → hold (this key up ends it); if the key-up is lost under hold, a "press again" can end it.
/// - macOS's own trigger: key up ends it, no latch.
///
/// Boundaries (capture-settlement.md "Timeout budget" / "Settlement rules"): maxSession graceful finish (max - settle proactive finalize), very short <500ms discard,
/// empty text ignored, button 2 cancels in any non-transient state.
@MainActor
final class VoiceCaptureSessionRunner {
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
    private let tapHoldDecisionWindow: Duration
    private let failureRecoveryDelay: Duration
    /// OCR fallback budget for context.asr: when the AX terminal state is empty, only non-empty lines that OCR parses within this time limit
    /// from capture start are sent up as a fallback (client provisional value, adjustable by product).
    private let asrContextFallbackBudget: Duration
    /// Class A precheck "no network interface" (judged from the resident monitor cache); nil = no precheck (test default).
    private let networkInterfaceStatus: (any NetworkInterfaceStatusSource)?
    /// Class A precheck "not signed in" (whether local credentials are held); nil = no precheck (test default).
    private let authTokenProvider: (any AuthTokenSource)?
    private let logHandler: @Sendable (String, LogLevel) -> Void
    var isTutorial = false
    /// Text delivery destination of this session; supplied by the caller before each key down starts a session.
    private(set) var delivery: VoiceCaptureDelivery = .focusedInput
    private weak var delegate: (any VoiceCaptureSessionRunnerDelegate)?

    // Runtime state (MainActor serial; generation guards against stale events)
    private(set) var session: VoiceCaptureSession?
    private(set) var generation = 0
    private var activeClient: (any SpeechSessionClient)?
    /// Capture ownership (route preparation, permission gate, start/stop, recording side-channel, metering) is independent of the session state machine.
    private let captureLine: DictationCaptureLine
    private var finalText = ""
    private var polishedText: String?
    /// polishDone.changed kept as-is: nil = polishDone not received (not requested / backend not enabled).
    private var polishChanged: Bool?
    /// polishDone.status kept as-is: nil = polishDone not received; failed = polish failed and degraded.
    private var polishStatus: VoicePolishStatus?
    /// polishDone.errorCode (server failure reason code: timeout/upstream/no_choices/finalize_fallback);
    /// nil when status=ok or polishDone was not received. Also kept in release (consumed by error-level logs and the record page's degradation marker).
    private var polishErrorCode: String?
    /// Session id sent down by the server's opened; carried out with completion at the terminal state and stored in DictationRecord for cross-side correlation.
    /// nil = the session never reached opened (failed before the handshake). Reset on every begin.
    private var serverSessionID: String?
    /// Second-pass conclusion of the latest final frame (whole-session semantics; nil = second pass not triggered; goes into the dictation record).
    private var lastSecondPass: String?
    // MARK: Visual context: capture and delivery of frozen-window OCR lines
    /// Frozen-window capture task; started after the key-down anchor. key-up does not cancel it (the OCR fallback resend window of context.asr,
    /// with the budget guard in deliverASRContext); cancelled on session finalization teardown / new-session begin.
    private var screenLineTask: Task<Void, Never>?
    // MARK: AX screen context (all scenes): one capture, two consumers (context.asr recognition enhancement + sceneContext polish)
    /// AX context capture task; started right after the key-down anchor (before scene determination, independent of the polish chain),
    /// cancelled on input end / teardown.
    private var axContextTask: Task<Void, Never>?
    /// AX capture result (`HostScreenTextContext`: ordered lines + line-level rects);
    /// nil = no AX lines. context.asr gets the full set exclusively, and it serves as the prefix block of the array sent up by sceneContext
    /// (`HostScreenLineMerger`) — both consumers read the same lines (the only capture in this session).
    private var screenTextContext: HostScreenTextContext?
    private var axContentLines: [String]? { screenTextContext?.lines }
    /// Recomputed once when the source result changes; start, update and DEBUG consume the same array.
    private var mergedContextLines: [String]?
    /// AX capture has resolved (success / failure / empty all count) — context.asr is delivered immediately; sceneContext
    /// merged delivery waits for both sources to be ready, to avoid delivering early and losing a source.
    private var axContextFinished = false
    /// Whether context.asr has been sent up (at most once; the single-snapshot invariant, same rule as screenLineDelivered).
    private var asrContextDelivered = false
    /// Capture result (captured or unavailable reason); nil = not yet complete.
    private var screenLineResult: HostScreenLinesCaptureResult?
    /// Moment OCR capture started (anchor of the context.asr fallback budget); nil = capture not started in this session.
    private var screenLineCaptureStartedAt: ContinuousClock.Instant?
    /// Whether lines have been sent up (merged into start or via context.polish); the delivery-side flag of the single-snapshot invariant.
    private var screenLineDelivered = false
    /// User input has ended (overlayStop semantics: hold key-up / tap press again / ✓ / maxSession).
    /// OCR results completing after key-up are discarded and not sent up.
    private var inputEnded = false
    /// Base scene context of this session (scene/appName); reused by start frame construction and visual-line resend.
    /// A resend carries only capture data — the style tier is session-level polish-layer configuration, frozen by the server at handshake, and need not be carried again.
    private var sceneBaseContext: SceneContextPayload?
    private var recordSourceContext: DictationSourceContext?
    private var endRequestedBeforeReady = false
    private var currentTimeouts: SpeechTimeouts?
    /// Class B connection bad-message marker (capture-settlement.md "Failure classification"): only recorded, does not interrupt recording,
    /// stays quiet meanwhile; settled when the user stops. The first marker is kept (later bad messages do not overwrite attribution).
    private var pendingConnectionFailure: SpeechFailure?
    private var confirmedLocalNetworkUnavailable = false
    /// closed received while recording: recognition-interrupted marker — does not stop the mic or prompt; when the user stops, settles with the
    /// recognition-interrupted outcome (takes priority over pendingConnectionFailure).
    private var recognitionInterruptedMark = false
    /// The session.finalize frame has been successfully delivered to the WS. When the settle watchdog fires, it attributes by this:
    /// not delivered = drain/send stuck on a dead link (connection failure); delivered = server finalization lost (recognition timeout).
    private var finalizeFrameSent = false

    // Cancellable task handles
    private var sessionTask: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var latchTimerTask: Task<Void, Never>?
    private var maxSessionTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    /// Dead-link probe task: active only during finalizing (started by enterFinalizing, cancelled by teardown).
    private var linkProbeTask: Task<Void, Never>?

    var hasActiveSession: Bool {
        session != nil
    }

    init(
        audioInputSource: any AudioInputSource,
        speechSessionStarter: any SpeechSessionStarter,
        capabilitiesProvider: any SpeechCapabilitiesSource,
        transcriptPublisher: any TranscriptPublishPort,
        transcriptTargetCapturer: (any TranscriptTargetCapturePort)?,
        settingsProvider: @escaping @Sendable () -> VoiceInputSettings,
        hotWordsProvider: @escaping @Sendable () async -> [String] = { [] },
        sceneEnvironmentCapturer: (any SceneEnvironmentSource)? = nil,
        screenLineCapturer: (any HostScreenLineSource)? = nil,
        sceneClassifier: any SceneClassifier,
        sleepClock: any SleepClock,
        minimumRecordingDuration: Duration = .milliseconds(500),
        tapHoldDecisionWindow: Duration = .milliseconds(400),
        failureRecoveryDelay: Duration = .milliseconds(1400),
        asrContextFallbackBudget: Duration = .seconds(2.5),
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in },
        audioRecorder: (any DictationAudioRecorder)? = nil,
        networkInterfaceStatus: (any NetworkInterfaceStatusSource)? = nil,
        authTokenProvider: (any AuthTokenSource)? = nil,
        recordingCue: (any DictationRecordingCuePort)? = nil,
        delegate: (any VoiceCaptureSessionRunnerDelegate)? = nil
    ) {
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
        self.tapHoldDecisionWindow = tapHoldDecisionWindow
        self.failureRecoveryDelay = failureRecoveryDelay
        self.asrContextFallbackBudget = asrContextFallbackBudget
        self.logHandler = logHandler
        self.networkInterfaceStatus = networkInterfaceStatus
        self.authTokenProvider = authTokenProvider
        self.delegate = delegate
        self.captureLine = DictationCaptureLine(
            audioInputSource: audioInputSource,
            audioRecorder: audioRecorder,
            sleepClock: sleepClock,
            recordingCue: recordingCue,
            logHandler: logHandler
        )
    }

    // MARK: - PTT trigger

    /// PTT key down. The screen voice key enters the tap/hold latch; a same-source press from a physical control while recording = end signal.
    func handleKeyDown(source: PhysicalControlSourceKind, delivery: VoiceCaptureDelivery = .focusedInput) async {
        self.delivery = delivery
        await transition(from: .keyDown(source: source))
    }

    /// PTT key up. Screen voice key released within 400ms → tap; other sources → end.
    func handleKeyUp() async {
        await transition(from: .keyUp)
    }

    /// End the current recording (overlay ✓ / board hold key up / tap press again).
    func requestEnd() async {
        await transition(from: .overlayStop)
    }

    /// Cancel (button 2 / overlay ×): discard and return to idle.
    func cancel() async {
        await transition(from: .overlayCancel)
    }

    func interrupt() async {
        guard let session, session.state == .preparing || session.state == .connecting || session.state == .recording else { return }
        await fail(.internalError, retainInterruptedCapture: true, captureInterrupted: true)
    }

    // MARK: - Transition rules

    private func transition(from event: VoiceCaptureSessionEvent) async {
        switch event {
        case .keyDown(let source):
            await transitionKeyDown(source: source)
        case .keyUp:
            await transitionKeyUp()
        case .overlayStop:
            await transitionOverlayStop()
        case .overlayCancel:
            await transitionOverlayCancel()

        case .permissionDenied:
            await fail(.permissionDenied)
        case .captureStartFailed:
            await fail(.internalError)
        case .capsLoaded:
            guard let session else { return }
            if session.state == .preparing {
                commit(state: .connecting)
            } else if session.state != .finalizing || !endRequestedBeforeReady {
                return
            }
        case .capsFailed(let error):
            await markConnectionFailure(mapCapabilitiesFailure(error))
        case .sessionStarted(let client, let endRequestedBeforeReady):
            await transitionSessionStarted(client: client, endRequestedBeforeReady: endRequestedBeforeReady)
        case .sessionStreamMissing:
            await fail(.internalError)
        case .sessionStartFailed(let error):
            // User already stopped (finalizing) → settle immediately; otherwise class B marker, recording continues, quiet meanwhile
            if session?.state == .finalizing, recognitionInterruptedMark == false {
                await fail(mapStartFailure(error), retainInterruptedCapture: true)
            } else {
                await markConnectionFailure(mapStartFailure(error))
            }
        case .latchTimerFired:
            transitionLatchTimerFired()
        case .audioPumpEnded:
            await transitionAudioPumpEnded()

        case .serverFinal(let text):
            transitionServerFinal(text)
        case .serverPolishDone(let polished, let changed, let status, let errorCode):
            transitionServerPolishDone(polished, changed: changed, status: status, errorCode: errorCode)
        case .serverError(let code, let message, let fatal):
            await transitionServerError(code: code, message: message, fatal: fatal)
        case .serverClosed:
            await transitionServerClosed()
        case .serverStreamEnded:
            await transitionServerStreamEnded()

        case .maxSessionDeadline:
            await transitionOverlayStop()
        case .settleTimeout:
            await transitionSettleTimeout()
        case .recoveryTimeout:
            transitionRecoveryTimeout()
        case .linkUnsatisfied:
            await transitionLinkUnsatisfied()
        }
    }

    private func transitionKeyDown(source: PhysicalControlSourceKind) async {
        // Same-source press again of the screen voice key in an active session (preparing/connecting/recording):
        // the end signal in tap mode, and "press again to end" after the key is lost in hold mode.
        if let session,
           Self.usesTapHoldSemantics(source),
           source == session.source,
           session.state == .preparing || session.state == .connecting || session.state == .recording {
            await transition(from: .overlayStop)
            return
        }

        // begin only from idle; failed is auto-cleared to start over (cancel recoveryTask then retry)
        if let session, session.state != .failed { return }
        if session?.state == .failed {
            recoveryTask?.cancel()
            recoveryTask = nil
            self.session = nil
        }
        await begin(source: source)
    }

    private func transitionKeyUp() async {
        guard let session, session.state != .failed else { return }

        if Self.usesTapHoldSemantics(session.source) {
            switch session.pushToTalkMode {
            case nil:
                // Latch undecided: released within 400ms → tap, recording continues, the next key down ends it.
                // a late keyUp after finalizing is a no-op.
                if session.state == .preparing || session.state == .connecting || session.state == .recording {
                    self.session?.pushToTalkMode = .tap
                    latchTimerTask?.cancel()
                    latchTimerTask = nil
                    commit()
                }
            case .hold:
                await transition(from: .overlayStop)
            case .tap:
                break   // Tap already decided: key up does nothing (ending relies on the next key down)
            }
            return
        }

        // Non-latched source: key up ends it. preparing also counts as ending (finalize right after opened),
        // otherwise the stop intent of a short PTT press would be lost and the session would keep recording once ready.
        if session.state == .preparing || session.state == .recording || session.state == .connecting {
            await transition(from: .overlayStop)
        }
    }

    private func transitionOverlayStop() async {
        guard let session else { return }
        // Input end = sceneContext delivery deadline (scene-routing.md "Delivery window semantics"): merged lines started but not yet delivered
        // (including those completing after key-up) are recorded as discarded and no longer sent up. The OCR capture task keeps running until session finalization
        // (cancelled by teardown) — the OCR fallback of context.asr is allowed to resend after key-up within budget
        // (see deliverASRContext; the server silently ignores late lines arriving after the engine started). AX capture is cancelled
        // at key-up: the cancellation itself is "AX terminal state empty" (deliverASRContext uses it to release the fallback).
        inputEnded = true
        axContextTask?.cancel()
        axContextTask = nil
        // After key-up cancels AX its terminal state is empty: the OCR fallback delivery previously blocked by "wait for AX terminal state"
        // is triggered here (already-landed lines are sent at once; later-landing ones are triggered by finishScreenLineCapture).
        if let client = activeClient {
            deliverASRContext(client: client)
        }
        switch session.state {
        case .recording:
            // Class B marker (recognition interrupted / connection bad message): do not finalize toward a dead session, settle directly by the marker
            if recognitionInterruptedMark {
                await settleRecognitionInterrupted()
            } else if let failure = pendingConnectionFailure {
                await fail(failure, retainInterruptedCapture: true)
            } else {
                guard let client = activeClient else { return }
                enterFinalizing()
                await drainAndFinalize(client: client)
            }
        case .preparing, .connecting:
            // Client not ready yet: remember the end intent; after opened, drain the captured audio and finalize.
            endRequestedBeforeReady = true
            // Tutorial keeps the device stream open until the session handshake
            // finishes. Stopping capture here was dropping almost every 1–2s
            // onboarding take before audio reached ASR.
            guard !isTutorial else { return }

            // keyUp goes straight to stop: do not wait for the caps fetch or WS handshake, end the physical capture immediately and enter
            // finalizing (semantics: input ended, processing). Buffered audio is drained by the pump after sessionStarted,
            // and finalize happens only after draining completes (the server ignores late audio after finalization).
            latchTimerTask?.cancel()
            latchTimerTask = nil
            enterFinalizing()
            await captureLine.endCapture()
            // Connection already dead (caps / connect failure already marked): the handshake will never arrive, skip finalizing and settle directly
            if let failure = pendingConnectionFailure {
                await fail(failure, retainInterruptedCapture: true)
            }
        case .idle, .finalizing, .failed:
            break
        }
    }

    private func transitionOverlayCancel() async {
        guard let session, session.state != .idle else { return }
        generation += 1
        let gen = generation
        let duration = Date().timeIntervalSince(session.startedAt)
        // Take the recording duration before teardown clears the capture line: afterwards recordedDuration is always nil.
        let recordingDuration = captureLine.recordedDuration
        logHandler("voice session cancelled sessionId=\(serverSessionID ?? "-") duration=\(String(format: "%.3f", duration))s", .info)

        // cancel explicitly cancels recoveryTask from failed; do not emit a second completion.
        let wasFailed = session.state == .failed
        if wasFailed {
            recoveryTask?.cancel()
            recoveryTask = nil
        }

        await captureLine.discardAudio()
        await teardown()
        guard isCurrent(gen) else { return }
        self.session = nil
        commitIdle(userMessage: nil)
        if !wasFailed {
            delegate?.captureRunnerDidComplete(
                VoiceSessionCompletion(
                    kind: .cancelled,
                    startedAt: session.startedAt,
                    sessionDuration: duration,
                    recordingDuration: recordingDuration,
                    audio: nil,
                    serverSessionID: serverSessionID,
                    secondPass: lastSecondPass,
                    sourceContext: recordSourceContext
                )
            )
        }
    }

    // MARK: - Session orchestration

    private func begin(source: PhysicalControlSourceKind) async {
        generation += 1
        let gen = generation
        let startedAt = Date()
        session = VoiceCaptureSession(
            source: source,
            state: .preparing,
            pushToTalkMode: nil,
            startedAt: startedAt
        )
        finalText = ""
        polishedText = nil
        polishChanged = nil
        polishStatus = nil
        polishErrorCode = nil
        serverSessionID = nil
        lastSecondPass = nil
        // The previous session's OCR task may still be running under the relaxed key-up semantics (finalization fallback window);
        // terminate it when the new session begins to prevent the frozen window from being bound wrongly (the generation guard is the fallback; cleaned up explicitly here).
        screenLineTask?.cancel()
        screenLineTask = nil
        axContextTask?.cancel()
        axContextTask = nil
        screenTextContext = nil
        mergedContextLines = nil
        axContextFinished = false
        asrContextDelivered = false
        screenLineResult = nil
        screenLineCaptureStartedAt = nil
        screenLineDelivered = false
        inputEnded = false
        sceneBaseContext = nil
        recordSourceContext = nil
        endRequestedBeforeReady = false
        pendingConnectionFailure = nil
        confirmedLocalNetworkUnavailable = false
        recognitionInterruptedMark = false
        finalizeFrameSent = false
        activeClient = nil
        captureLine.resetForNewSession()
        commit()

        // Class A precheck: locally determinable facts, judged at keyDown, prompted immediately, mic not started (capture-settlement.md "Failure classification").
        // Sign-in is only a precondition of SlashVibe Cloud; speech recognition plugins need no account.
        if settingsProvider().speechEngine == .slashVibeCloud, let authTokenProvider {
            let hasCredentials = await authTokenProvider.hasLocalCredentials()
            guard isCurrent(gen) else { return }
            if !hasCredentials {
                await fail(.loginRequired)
                return
            }
        }
        // notReady passes — a false kill costs more than a miss; a real network outage is covered by the class B connect timeout.
        if let networkInterfaceStatus {
            do {
                if try await networkInterfaceStatus.currentStatus() == .unsatisfied {
                    confirmedLocalNetworkUnavailable = true
                    await fail(.networkUnavailable)
                    return
                }
            } catch {
                logHandler("network interface status not ready; proceeding", .debug)
            }
        }

        // Capture goes first (inside the capture line: route preparation → permission gate → start capture, retry once on failure → recording side-channel).
        // Nobody consumes the stream before the WS handshake completes; it is buffered inside AsyncThrowingStream.
        // The audio pump (non-main actor) starts after opened, so sending is not slowed by main-actor scheduling.
        let captureOutcome = await captureLine.begin(
            source: source,
            recordAudio: !isTutorial,
            sampleRate: settingsProvider().sampleRate,
            shouldContinue: { [weak self] in
                guard let self else { return false }
                return self.isCurrent(gen) && self.session != nil
            }
        )
        switch captureOutcome {
        case .permissionDenied:
            await transition(from: .permissionDenied)
            return
        case .captureStartFailed:
            await transition(from: .captureStartFailed)
            return
        case .superseded:
            return
        case .started:
            break
        }

        // Screen voice key: start the tap/hold latch timer (≤400ms decision, earlier than pipeline readiness)
        if Self.usesTapHoldSemantics(source) {
            latchTimerTask?.cancel()
            latchTimerTask = Task { [weak self] in
                guard let self else { return }
                try? await self.sleepClock.sleep(for: self.tapHoldDecisionWindow)
                guard !Task.isCancelled,
                      let session = self.session,
                      Self.usesTapHoldSemantics(session.source),
                      session.pushToTalkMode == nil
                else { return }
                await self.transition(from: .latchTimerFired)
            }
        }

        // Session orchestration: permission → target capture → caps/settings → create WS → event loop
        sessionTask?.cancel()
        sessionTask = Task { [weak self] in
            await self?.runSession(gen: gen)
        }
    }

    /// Software identity is independent of polish; web recognition is read only when the user has enabled AX context.
    /// Returns a pure value, committed by the caller after the generation check, to keep a late capture from leaking into a new session.
    private func captureSceneBaseContext(settings: VoiceInputSettings) async -> (source: DictationSourceContext?, payload: SceneContextPayload?) {
        guard let capturer = sceneEnvironmentCapturer else { return (nil, nil) }
        let identity = await capturer.captureAppIdentity(includeBrowserURL: settings.useAXApplicationContext)
        let classification = await sceneClassifier.classify(identity: identity)
        let applicationName: String?
        if identity.url != nil {
            applicationName = await sceneClassifier.classify(identity: AppIdentity(
                bundleId: identity.bundleId, displayName: identity.displayName
            )).appName
        } else {
            applicationName = identity.displayName
        }
        let source = DictationSourceResolver.resolve(identity: identity, classification: classification,
                                                     applicationName: applicationName)
        // The full URL and screen body text are not written to records or logs; for unknown websites only the domain is kept. The server still honors the original polish switch.
        let payload = settings.polishEnabled && settings.scenePolishEnabled
            ? SceneContextPayload(scene: classification.scene, appName: classification.appName)
            : nil
        return (source, payload)
    }

    /// Start frozen-window visual capture (in parallel with caps loading / WS handshake).
    /// Eligibility is already decided by the caller (useScreenOCRContext on + a collector exists, decoupled from the polish chain).
    private func startScreenLineCapture(gen: Int) {
        guard let capturer = screenLineCapturer else { return }
        screenLineCaptureStartedAt = ContinuousClock.now
        screenLineTask = Task { [weak self] in
            guard let self else { return }
            let startedAt = ContinuousClock.now
            let result = await capturer.captureLines()
            let elapsedMs = Self.elapsedMilliseconds(startedAt.duration(to: ContinuousClock.now))
            // Late results after a key-up cancel (drop) or after teardown are no longer consumed
            guard !Task.isCancelled, self.isCurrent(gen), self.session != nil else { return }
            self.finishScreenLineCapture(gen: gen, result: result, elapsedMs: elapsedMs)
        }
    }

    /// Start AX screen-context capture (all scenes, in parallel with scene determination / frozen-window OCR).
    /// Eligibility is already decided by the caller (useAXApplicationContext on; the Accessibility authorization is
    /// checked inside the collector, returning nil when unauthorized). The result has two consumers: context.asr immediate delivery
    /// (second-pass recognition) + sceneContext merged delivery (polish).
    private func startAXContextCapture(gen: Int) {
        guard let capturer = sceneEnvironmentCapturer else { return }
        axContextTask = Task { [weak self] in
            guard let self else { return }
            let startedAt = ContinuousClock.now
            let captured = await capturer.captureScreenContext()
            let elapsedMs = Self.elapsedMilliseconds(startedAt.duration(to: ContinuousClock.now))
            // Late results after a key-up cancel and after teardown are no longer consumed
            guard !Task.isCancelled, self.isCurrent(gen), self.session != nil else { return }
            self.finishAXContextCapture(context: captured, elapsedMs: elapsedMs)
        }
    }

    /// AX capture resolved: source lines land (failure / empty = no AX lines, and that terminal state unlocks the OCR fallback decision
    /// of context.asr), then two-way delivery — context.asr is sent up immediately (without waiting for OCR: earlier word extraction =
    /// earlier second-pass vocabulary); sceneContext merged delivery waits for OCR to be ready (or start-frame merging).
    private func finishAXContextCapture(context: HostScreenTextContext?, elapsedMs: Int) {
        screenTextContext = context
        axContextFinished = true
        logHandler(
            "ax context resolved lines=\(axContentLines?.count ?? 0) elapsedMs=\(elapsedMs)",
            .debug
        )
        if let client = activeClient { deliverASRContext(client: client) }
        refreshMergedContext()
        if let client = activeClient { deliverScreenLines(client: client) }
    }

    /// Capture complete: record the result and deliver on a best-effort basis (sceneContext merged lines + the AX-empty fallback of context.asr).
    /// An OCR failure also attempts sceneContext delivery (AX-derived lines as fallback); before both sources are ready, delivery silently waits
    /// and is triggered when the other source completes (same for the start-frame merge path).
    private func finishScreenLineCapture(
        gen: Int,
        result: HostScreenLinesCaptureResult,
        elapsedMs: Int
    ) {
        screenLineResult = result
        refreshMergedContext()
        logHandler("screen OCR resolved outcome=\(result.debugToken) elapsedMs=\(elapsedMs)", .debug)
        if case .captured(let snapshot) = result, inputEnded {
            // Race fallback: when inputEnded being set interleaves with capture completion, sceneContext is discarded and not sent up;
            // the OCR fallback of context.asr is not subject to the key-up deadline (still resent within budget).
            logHandler(
                "screen lines dropped reason=afterKeyUp lines=\(snapshot.lines.count) chars=\(snapshot.charCount)",
                .debug
            )
            if let client = activeClient {
                deliverASRContext(client: client)
            }
            return
        }
        if let client = activeClient {
            deliverASRContext(client: client)
            deliverScreenLines(client: client)
        }
    }

    /// context.asr delivery (source priority): non-empty AX lines are sent as soon as parsed (without waiting for OCR — arrive early, extract words early,
    /// inject the second-pass vocabulary early; key-up deadline); AX terminal state empty → OCR captured
    /// non-empty lines as fallback — OCR results are sent only if produced within asrContextFallbackBudget from capture start, and are not subject to
    /// the key-up deadline (a short session landing before finalization can still resend; the server silently ignores late lines arriving after the engine
    /// started). AX terminal state empty = parsed with no lines (failed/empty/switch off), or a pending capture cancelled at key-up
    /// (single capture; no lines will come after cancellation — the common shape when a short session is cancelled by finalization before AX lands).
    /// At most once; the fallback can only trigger after the AX terminal state, so there is no out-of-order "fallback already sent then an AX line arrives".
    /// Only metering is recorded; the raw screen lines never enter logs (privacy red line).
    private func deliverASRContext(client: any SpeechSessionClient) {
        guard !asrContextDelivered else { return }
        if let lines = axContentLines, !lines.isEmpty {
            guard !inputEnded else { return }
            sendASRContext(client: client, lines: lines, source: "ax")
            return
        }
        guard axContextFinished || inputEnded else { return }
        guard let startedAt = screenLineCaptureStartedAt,
              startedAt.duration(to: .now) <= asrContextFallbackBudget,
              case .captured(let snapshot) = screenLineResult,
              !snapshot.lines.isEmpty else { return }
        sendASRContext(client: client, lines: snapshot.lines, source: "ocr")
    }

    private func sendASRContext(client: any SpeechSessionClient, lines: [String], source: String) {
        asrContextDelivered = true
        logHandler(
            "asr context sent source=\(source) lines=\(lines.count) chars=\(lines.reduce(0) { $0 + $1.count })",
            .info
        )
        // Strong capture: short-lived send task (the protocol is not class-bound so weak is impossible); failures silent (best-effort).
        Task {
            try? await client.sendASRContext(lines: lines)
        }
    }

    private func refreshMergedContext() {
        let ocr: [String]?
        var ocrRects: [[HostScreenRect?]]?
        if case .captured(let snapshot) = screenLineResult {
            ocr = snapshot.lines
            ocrRects = snapshot.lineRects
        } else {
            ocr = nil
        }
        mergedContextLines = HostScreenLineMerger.mergedScreenLines(
            axLines: axContentLines,
            axRects: screenTextContext?.lineRects,
            ocrLines: ocr,
            ocrRects: ocrRects
        )
    }

    /// Merged delivery: AX-derived lines first + OCR lines after form a single screenLines
    /// array, resent via context.polish (best-effort: send failures silent, do not block the main path).
    /// Delivered only when both sources are ready (AX parsed + OCR parsed), at most once; when OCR fails, AX-derived lines are sent as fallback;
    /// when both sources are empty this session has no screen context. Key-up deadline guard: no sending once input has ended.
    private func deliverScreenLines(client: any SpeechSessionClient) {
        guard !inputEnded,
              !screenLineDelivered,
              axContextFinished,
              screenLineResult != nil,
              let base = sceneBaseContext else { return }
        guard let merged = mergedContextLines else { return }
        screenLineDelivered = true
        logHandler(
            "screen lines delivered via=polish lines=\(merged.count) axLines=\(axContentLines?.count ?? 0) chars=\(merged.reduce(0) { $0 + $1.count })",
            .debug
        )
        // Resend pure capture data (scene/appName/screenLines). The server's styleLevel is
        // session-level polish-layer configuration (frozen at handshake); a resend without it does not lose the tier.
        let payload = SceneContextPayload(scene: base.scene, appName: base.appName, screenLines: merged)
        // Strong capture: short-lived send task (the protocol is not class-bound so weak is impossible); failures silent (best-effort resend).
        Task {
            try? await client.replaceSceneContext(with: payload)
        }
    }

    nonisolated static func elapsedMilliseconds(_ duration: Duration) -> Int {
        let components = duration.components
        let milliseconds = components.seconds * 1_000
            + components.attoseconds / 1_000_000_000_000_000
        return max(0, Int(clamping: milliseconds))
    }

    private func runSession(gen: Int) async {
        guard isCurrent(gen), session != nil else { return }

        // Focus target capture (captured at key down, cleared at teardown) — the target window is frozen at the same linearization point
        // (AX focused window → exact CGWindowID binding), and visual capture takes the frozen snapshot from here.
        await transcriptTargetCapturer?.captureCurrentTarget()
        guard isCurrent(gen), session != nil else { return }

        // caps + settings → session.start parameters
        // Hotwords and capabilities are fetched concurrently: hotwords do not depend on caps, and starting early shortens the serial wait before "start connecting".
        // AX capture starts first (all scenes): it looks only at the user's AX switch, does not wait for scene determination, and does not depend on the polish chain —
        // the parse result immediately feeds context.asr (word-extraction input; arrive early, inject the second-pass vocabulary early). Scene determination (millisecond-level
        // AX read) follows right after; when the OCR sub-switch is on, it starts
        // frozen-window OCR (decoupled from the polish chain, feeding the polish merged lines + the AX-empty fallback of context.asr), fully in parallel with
        // caps loading / the WS handshake, so session.start does not block on capture.
        async let hotWords = hotWordsProvider()
        var settings = settingsProvider()
        if delivery == .screenOther {
            // Dictation in the Other row fills back the original text and requests no polish; the scene polish context is also no longer sent up.
            settings.polishEnabled = false
        }
        if settings.useAXApplicationContext, sceneEnvironmentCapturer != nil {
            startAXContextCapture(gen: gen)
        } else {
            // AX off (or no collector): synthesize a "parsed with no lines" terminal state — the sceneContext delivery guard
            // (send only when both sources are ready) is released by it, so OCR alone can be sent up (same semantics as the degraded path on capture failure).
            axContextFinished = true
        }
        let capturedContext = await captureSceneBaseContext(settings: settings)
        guard isCurrent(gen), session != nil else { return }
        let sceneBase = capturedContext.payload
        sceneBaseContext = sceneBase
        recordSourceContext = capturedContext.source
        // OCR capture is decoupled from the polish chain (symmetric to the AX chain): it looks only at useScreenOCRContext (+ screen recording
        // authorization, checked inside the collector). Two consumers: sceneContext merged lines (still requiring the polish chain on,
        // guarded by sceneBaseContext) + the AX-empty fallback of context.asr (within budget). When off, synthesize a
        // "parsed with no lines" terminal state — the sceneContext delivery guard is released by it, so AX alone can be sent up.
        if settings.useScreenOCRContext, screenLineCapturer != nil {
            startScreenLineCapture(gen: gen)
        } else {
            screenLineResult = .unavailable(.featureDisabled)
        }

        let caps: SpeechCapabilities
        do {
            caps = try await capabilitiesProvider.load()
        } catch {
            logHandler("capabilities load failed: \(error)", .error)
            guard isCurrent(gen), session != nil else { return }
            await transition(from: .capsFailed(error))
            return
        }
        guard isCurrent(gen), session != nil else { return }

        currentTimeouts = caps.timeouts
        // Both sources (AX + OCR) resolved → merge the array into the start frame (first-priority channel); if either is not ready,
        // start goes first (scene/appName), and once the results are complete they are resent via context.polish (single-snapshot invariant: at most once).
        var initialContext = sceneBase
        if sceneBase != nil,
           axContextFinished,
           screenLineResult != nil,
           !screenLineDelivered {
            if let merged = mergedContextLines {
                screenLineDelivered = true
                logHandler(
                    "screen lines delivered via=start lines=\(merged.count) axLines=\(axContentLines?.count ?? 0) chars=\(merged.reduce(0) { $0 + $1.count })",
                    .debug
                )
                initialContext = SceneContextPayload(scene: sceneBase?.scene ?? .other, appName: sceneBase?.appName, screenLines: merged)
            }
        }
        let request = SpeechSessionRequestBuilder.makeRequest(
            caps: caps,
            settings: settings,
            hotWords: await hotWords,
            sceneContext: initialContext,
            // Second-pass resource negotiation: declare as soon as context.asr capture will be attempted (either AX or OCR on).
            // The semantics are intent, not success — declared even if authorization fails, the only cost being server-side buffering within the window; if both sources are off
            // context.asr is never sent, and declaring would only make the server wait out the 2s window for nothing.
            asrContextPlanned: settings.useAXApplicationContext || settings.useScreenOCRContext
        )
        await transition(from: .capsLoaded)
        guard isCurrent(gen), canContinueSessionHandshake else { return }

        // Create the WS session (opened wait budget = caps handshake, sent down by the server, with the starter as fallback)
        let client: any SpeechSessionClient
        do {
            client = try await speechSessionStarter.start(request, handshakeTimeout: caps.timeouts.handshake)
        } catch {
            logHandler("speech session start failed: \(error)", .error)
            guard isCurrent(gen), session != nil else { return }
            await transition(from: .sessionStartFailed(error))
            return
        }
        guard isCurrent(gen), canContinueSessionHandshake else {
            await client.close()
            return
        }
        // opened (including sessionId) was already consumed by the starter's event loop while it waited for the handshake, and this session's event loop
        // cannot see it — read the session id from the client. The session id goes into the unified log: a release incident can query the server directly by log
        // (CloudWatch/Loki search by sessionId).
        if let sessionID = await client.serverSessionID() {
            serverSessionID = sessionID
        }
        // Flush context.asr as early as possible: AX lines already parsed during the handshake are sent up immediately (early extraction, early
        // injection); AX empty + OCR already landed during the handshake takes the fallback.
        // Later results are delivered by finishAXContextCapture / finishScreenLineCapture.
        deliverASRContext(client: client)
        logHandler("speech session opened sessionId=\(serverSessionID ?? "-")", .info)

        // sessionStarted: on the normal path commit recording and start the audio pump; if the handshake phase already asked to end,
        //    the Board path keeps the already-published finalizing, other inputs keep the existing recording → finalizing,
        //    and both drain the capture stream first, then finalize to the server.
        await transition(from: .sessionStarted(client: client, endRequestedBeforeReady: endRequestedBeforeReady))
        guard isCurrent(gen), session != nil else { return }

        // Late resend of visual lines: OCR that completed during the handshake and was not yet delivered is sent up via context.polish
        // (accepted before server-side polish starts; the key-up deadline is decided by overlayStop, with deliver guarding once more internally).
        deliverScreenLines(client: client)

        // maxSession is started only while still in recording; sessionStarted(flag true) has already entered
        // finalizing, where finalize has cancelled the latch/maxSession and started settle.
        if session?.state == .recording {
            startMaxSessionWatchdog(caps: caps)
        }

        for await event in client.events {
            guard isCurrent(gen), session != nil else { return }
            switch event {
            case .opened(let sessionID):
                // On the production path opened was already consumed by the starter (see runSession comment); this branch serves
                // test doubles (events sent straight into this loop) and potential multi-path implementations.
                if let sessionID {
                    serverSessionID = sessionID
                }
            case .speechStarted, .utteranceEnded:
                break
            case .final(let text, let secondPass):
                lastSecondPass = secondPass
                await transition(from: .serverFinal(text: text))
            case .polishDone(let polished, let changed, let status, let errorCode):
                await transition(from: .serverPolishDone(polished: polished, changed: changed, status: status, errorCode: errorCode))
            case .error(let code, let message, let fatal):
                await transition(from: .serverError(code: code, message: message, fatal: fatal))
                if session?.state == .failed || !isCurrent(gen) { return }
            case .closed:
                await transition(from: .serverClosed)
                return
            }
        }

        // Stream ended without closed → transport failure (a cancel triggered by teardown does not count)
        guard isCurrent(gen), !Task.isCancelled, session != nil else { return }
        await transition(from: .serverStreamEnded)
    }

    /// Audio pump: sends the capture stream straight to the client in a separate task (not via main-actor scheduling,
    /// to avoid send lag when the main actor is busy letting finalize reach the server before the audio).
    /// Exits from here when the stream ends naturally (stopCapture) or terminates abnormally; the caller decides whether it is a failure.
    private nonisolated static func pumpAudio(
        stream: AsyncThrowingStream<AudioChunk, Error>,
        to client: any SpeechSessionClient,
        audioSession: (any DictationAudioRecordingSession)?,
        captureMeter: AudioCaptureMeter?,
        onSendError: @escaping @Sendable (String, LogLevel) -> Void
    ) async {
        var sendFailureCount = 0
        do {
            for try await chunk in stream {
                audioSession?.append(chunk.data)
                captureMeter?.add(chunk.data.count)
                do {
                    try await client.send(pcm: chunk.data)
                } catch {
                    // A single-chunk send failure does not end the session (the next chunk may recover): the first warning leaves a trace, later failures of the same kind go only to debug
                    sendFailureCount += 1
                    if sendFailureCount == 1 {
                        onSendError("audio send failed: \(error.localizedDescription)", .warning)
                    } else {
                        onSendError("audio send failed count=\(sendFailureCount): \(error.localizedDescription)", .debug)
                    }
                }
            }
        } catch {
            onSendError("audio capture stream failed: \(error.localizedDescription)", .error)
        }
    }

    private func startAudioPump(gen: Int, stream: AsyncThrowingStream<AudioChunk, Error>, client: any SpeechSessionClient) {
        audioTask?.cancel()
        captureLine.markPumpStarted()
        audioTask = Task { [weak self] in
            guard let self else { return }
            await Self.pumpAudio(
                stream: stream,
                to: client,
                audioSession: self.captureLine.recordingSession,
                captureMeter: self.captureLine.captureMeter,
                onSendError: self.logHandler
            )
            // Pump ended but the session is still recording and has not proactively finalized = capture source stopped abnormally → session fails.
            // Bind to the session with generation, so the previous session's pump ending after a new session has begun does not kill it by mistake.
            guard !Task.isCancelled,
                  self.generation == gen,
                  self.session != nil
            else { return }
            await self.transition(from: .audioPumpEnded)
        }
    }

    /// Drain finalization: stop capture (stream ends) → wait for the audio pump to send all buffered chunks → only then finalize.
    /// Guarantees the server receives all audio before entering the finalization phase (the server ignores late audio after finalization).
    private func drainAndFinalize(client: any SpeechSessionClient) async {
        let gen = generation
        await captureLine.stopIfNotEnded()
        await audioTask?.value
        guard isCurrent(gen), session != nil else { return }
        await finalize(client: client)
    }

    // MARK: - Finalization

    /// Unified commit point for entering finalizing: commit the state and arm the settle watchdog and dead-link probe.
    /// Draining the buffer, sending finalize and waiting for finalization all happen in the finalizing state; the watchdog bounds the whole span from entry
    /// (capture-settlement.md "Timeout budget"), not depending on any single await returning.
    private func enterFinalizing() {
        session?.state = .finalizing
        commit()
        startSettleWatchdog()
        startLinkProbe()
    }

    /// Finalize-frame send budget: a single-frame send on an established connection completes in milliseconds on a healthy path;
    /// exceeding the budget counts as a dead link. Client hard abort (capture-settlement.md "Timeout budget") —
    /// URLSessionWebSocketTask's send is not bound by the URLSession timeout, so a budget must be set explicitly.
    private static let finalizeSendBudget: Duration = .seconds(5)

    /// Finalize send with a budget: when the budget expires, cancel the send task. URLSession's async send
    /// responds to cooperative cancellation; on the catch side a cancellation error and a real send error both count as connection failure, with the same dead-link semantics.
    private func sendFinalizeFrame(client: any SpeechSessionClient) async throws {
        let send = Task { try await client.finalize() }
        let budget = Task { [weak self] in
            guard let self else { return }
            try? await self.sleepClock.sleep(for: Self.finalizeSendBudget)
            guard !Task.isCancelled else { return }
            send.cancel()
        }
        do {
            try await send.value
        } catch {
            budget.cancel()
            throw error
        }
        budget.cancel()
    }

    private func finalize(client: any SpeechSessionClient) async {
        let gen = generation
        guard isCurrent(gen), let session,
              session.state == .recording ||
                (session.state == .finalizing && captureLine.captureEndExpected)
        else { return }

        // cancel the latch / maxSession on entering finalizing, so a late latch or maxSession has no side effect in finalizing.
        latchTimerTask?.cancel()
        latchTimerTask = nil
        maxSessionTask?.cancel()
        maxSessionTask = nil

        if session.state == .recording {
            // Tutorial path: stopping during the handshake keeps the capture, briefly passes through recording after opened, and enters finalizing from here.
            enterFinalizing()
        }
        do {
            try await sendFinalizeFrame(client: client)
            finalizeFrameSent = true
            guard isCurrent(gen), self.session?.state == .finalizing else { return }
        } catch {
            guard isCurrent(gen), self.session != nil else { return }
            await fail(.connectionFailed)
        }
    }

    private func completeSession(gen: Int) async {
        guard isCurrent(gen), let session else { return }
        let duration = Date().timeIntervalSince(session.startedAt)
        // Very-short discard uses the recording duration (capture start → stop intent): the settlement wall clock includes handshake and finalization waits,
        // and comparing it to the threshold would make the `<500ms` branch never hold in production. teardown clears the capture line,
        // so the decision and completion share the value taken here.
        let recordingDuration = captureLine.recordedDuration
        let decisionDuration = recordingDuration ?? duration
        let result = makeResult()

        let decision = await VoiceCompletionDecider(
            minimumRecordingDuration: minimumRecordingDuration,
            transcriptPublisher: transcriptPublisher,
            delivery: delivery
        ).complete(recordingDuration: .seconds(decisionDuration), result: result)

        guard isCurrent(gen) else { return }
        await teardown()
        guard isCurrent(gen) else { return }
        self.session = nil

        switch decision {
        case .discardTooShort:
            await captureLine.discardAudio()
            logHandler("voice session discarded (too short) recordedDuration=\(String(format: "%.3f", decisionDuration))s", .debug)
            commitIdle(userMessage: nil)
            delegate?.captureRunnerDidComplete(
                VoiceSessionCompletion(
                    kind: .discardedTooShort,
                    startedAt: session.startedAt,
                    sessionDuration: duration,
                    recordingDuration: recordingDuration,
                    audio: nil,
                    serverSessionID: serverSessionID,
                    secondPass: lastSecondPass,
                    sourceContext: recordSourceContext
                )
            )
        case .discardEmpty:
            // No speech detected (server finalized normally but no text): same criterion as WS_NO_SPEECH — the complete audio is stored as a
            // "recording empty" record for playback checking, with a prompt to check the microphone, rather than being silently dropped
            let emptyAudio = await captureLine.finishAudio(retention: .full)
            logHandler("voice session discarded (empty) duration=\(String(format: "%.3f", duration))s", .debug)
            commitIdle(userMessage: Self.userMessage(key: "voice.error.noAudioInput"))
            delegate?.captureRunnerDidComplete(
                VoiceSessionCompletion(
                    kind: .discardedEmpty,
                    startedAt: session.startedAt,
                    sessionDuration: duration,
                    recordingDuration: recordingDuration,
                    audio: emptyAudio,
                    audioDuration: captureLine.audioDuration(of: emptyAudio),
                    serverSessionID: serverSessionID,
                    secondPass: lastSecondPass,
                    sourceContext: recordSourceContext
                )
            )
        case .deliverToScreen:
            guard let result else {
                preconditionFailure("Screen Other delivery requires a transcript result")
            }
            let screenAudio = await captureLine.finishAudio(retention: .full)
            logHandler(
                "voice session delivered to screen chars=\(result.original.count) duration=\(String(format: "%.3f", duration))s",
                .info
            )
            commitIdle(userMessage: nil)
            delegate?.captureRunnerDidComplete(
                VoiceSessionCompletion(
                    kind: .deliveredToScreen(result: result),
                    startedAt: session.startedAt,
                    sessionDuration: duration,
                    recordingDuration: recordingDuration,
                    audio: screenAudio,
                    audioDuration: captureLine.audioDuration(of: screenAudio),
                    serverSessionID: serverSessionID,
                    secondPass: lastSecondPass,
                    sourceContext: recordSourceContext
                )
            )
        case .deliver(let text, let outcome):
            if outcome == .clipboardWriteFailed {
                let audio = await captureLine.finishAudio(retention: .full)
                commitIdle(userMessage: Self.userMessage(key: "voice.error.clipboardWriteFailed"))
                delegate?.captureRunnerDidComplete(VoiceSessionCompletion(
                    kind: .failed(failure: .internalError), startedAt: session.startedAt,
                    sessionDuration: duration, recordingDuration: recordingDuration, audio: audio, audioDuration: captureLine.audioDuration(of: audio), serverSessionID: serverSessionID,
                    secondPass: lastSecondPass, sourceContext: recordSourceContext
                ))
                return
            }
            let deliveredAudio = await captureLine.finishAudio(retention: .full)
            let deliveredResult = VoiceTranscriptResult(
                original: result?.original ?? text,
                polished: text,
                polishChanged: result?.polishChanged,
                polishStatus: result?.polishStatus
            )
            // Polish-failure degraded delivery: the outcome prompt tells the user explicitly (so the user does not think polish succeeded with no change)
            let polishFailed = result?.polishStatus == .failed
            let userMessage: UserFacingMessage = switch (outcome, polishFailed) {
            case (.pasted, true):
                Self.userMessage(key: "voice.outcome.pastedPolishFailed")
            case (.pasted, false):
                Self.userMessage(key: "voice.outcome.pasted")
            case (.copiedToClipboard, true):
                Self.userMessage(key: "voice.outcome.copiedPolishFailed")
            case (.copiedToClipboard, false):
                Self.userMessage(key: "voice.outcome.copied")
            case (.clipboardWriteFailed, _):
                preconditionFailure("Failed clipboard delivery must not enter successful completion")
            }
            let outcomeLabel = switch outcome {
            case .pasted: "pasted"
            case .copiedToClipboard: "copied"
            case .clipboardWriteFailed: preconditionFailure("Failed delivery has no success label")
            }
            logHandler(
                "voice session delivered sessionId=\(serverSessionID ?? "-") chars=\(text.count) outcome=\(outcomeLabel) duration=\(String(format: "%.3f", duration))s\(polishFailed ? " polish=degraded" : "")",
                .info
            )
            commitIdle(userMessage: userMessage)
            delegate?.captureRunnerDidComplete(
                VoiceSessionCompletion(
                    kind: .delivered(result: deliveredResult, outcome: outcome),
                    startedAt: session.startedAt,
                    sessionDuration: duration,
                    recordingDuration: recordingDuration,
                    audio: deliveredAudio,
                    audioDuration: captureLine.audioDuration(of: deliveredAudio),
                    serverSessionID: serverSessionID,
                    secondPass: lastSecondPass,
                    sourceContext: recordSourceContext
                )
            )
        }
    }

    private func fail(
        _ failure: SpeechFailure,
        retainInterruptedCapture: Bool = false,
        captureInterrupted: Bool = false
    ) async {
        guard let session, session.state != .failed else { return }
        // fail also advances generation, so events already queued by an old runSession/audioTask after failed are not processed.
        generation += 1
        let gen = generation
        self.session?.state = .failed
        let duration = Date().timeIntervalSince(session.startedAt)
        logHandler("voice session failed sessionId=\(serverSessionID ?? "-") failure=\(failure)", .error)

        if retainInterruptedCapture {
            // Freeze the old session's events first, then drain the capture buffer; no more PCM can be appended after finish.
            sessionTask?.cancel()
            await captureLine.endCapture()
            guard isCurrent(gen), self.session?.state == .failed else { return }
            if let audioTask {
                await audioTask.value
            } else {
                await captureLine.drainUnpumpedStream()
            }
            guard isCurrent(gen), self.session?.state == .failed else { return }
        }

        let emptyCapture = captureLine.isEmptyCapture
        let failedAudio = await captureLine.finishAudio(retention: emptyCapture ? .headerShellOnly : .full)
        let recordingDuration = captureLine.recordedDuration
        await teardown()

        // Revalidate after await: during teardown a keyDown/cancel may have started a new session or cleared the session.
        guard isCurrent(gen), self.session?.state == .failed else { return }
        let recordingSaved = await delegate?.captureRunnerDidCompleteFailure(
            VoiceSessionCompletion(
                kind: .failed(failure: failure),
                startedAt: session.startedAt,
                sessionDuration: duration,
                recordingDuration: recordingDuration,
                audio: failedAudio,
                audioDuration: captureLine.audioDuration(of: failedAudio),
                serverSessionID: serverSessionID,
                secondPass: lastSecondPass,
                sourceContext: recordSourceContext
            )
        ) ?? false
        guard isCurrent(gen), self.session?.state == .failed else { return }
        let hasAudio = failedAudio.map { $0.byteCount > DictationAudioFile.wavHeaderByteCount } ?? false
        let userMessage = failureMessage(for: failure,
            recordingSaved: recordingSaved && hasAudio, captureInterrupted: captureInterrupted)
        commit(userMessage: userMessage)

        // Transient failures auto-return to idle: failures that need user action (empty-capture microphone prompt, not signed in) stay for 2.8s
        // to leave enough reading time, the rest keep 1.4s; pressing again/cancelling in the meantime can start over directly.
        let needsUserAction = failure == .loginRequired
            || ((emptyCapture || failure.isNoSpeechVerdict)
                && failure != .permissionDenied && userMessage.key != "voice.error.requiresLogin")
        let recoveryDelay = needsUserAction ? Duration.seconds(2.8) : failureRecoveryDelay
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            try? await self.sleepClock.sleep(for: recoveryDelay)
            guard !Task.isCancelled,
                  self.generation == gen,
                  self.session?.state == .failed
            else { return }
            await self.transition(from: .recoveryTimeout)
        }
    }

    /// Recognition-interrupted settlement (capture-settlement.md "Settlement rules"): the user stops after a closed marker while recording.
    /// No text is pasted (a half-finished text pasted silently would be taken as a complete result); the first-half final text and the full recording
    /// go into the dictation record together; the prompt follows the record save result, and an empty-shell audio does not report a successful save.
    private func settleRecognitionInterrupted() async {
        guard let session, session.state != .failed else { return }
        generation += 1
        let gen = generation
        self.session?.state = .failed
        let duration = Date().timeIntervalSince(session.startedAt)
        logHandler(
            "voice session recognition-interrupted sessionId=\(serverSessionID ?? "-") partialChars=\(finalText.count) duration=\(String(format: "%.3f", duration))s",
            .warning
        )

        // Finalization order is isomorphic to the failure path: freeze events, stop the mic, drain the buffer into the recording side-channel; no more PCM is appended after finish
        sessionTask?.cancel()
        await captureLine.endCapture()
        guard isCurrent(gen), self.session?.state == .failed else { return }
        if let audioTask {
            await audioTask.value
        } else {
            await captureLine.drainUnpumpedStream()
        }
        guard isCurrent(gen), self.session?.state == .failed else { return }

        let audio = await captureLine.finishAudio(retention: .full)
        let hasPlayableAudio = audio.map { $0.byteCount > DictationAudioFile.wavHeaderByteCount } ?? false
        let recordingDuration = captureLine.recordedDuration
        await teardown()
        guard isCurrent(gen), self.session?.state == .failed else { return }

        let recordingSaved = await delegate?.captureRunnerDidCompleteFailure(
            VoiceSessionCompletion(
                kind: .recognitionInterrupted(partial: makeResult()),
                startedAt: session.startedAt,
                sessionDuration: duration,
                recordingDuration: recordingDuration,
                audio: audio,
                audioDuration: captureLine.audioDuration(of: audio),
                serverSessionID: serverSessionID,
                secondPass: lastSecondPass,
                sourceContext: recordSourceContext
            )
        ) ?? false
        guard isCurrent(gen), self.session?.state == .failed else { return }
        let message = failureMessage(for: .connectionFailed,
            recordingSaved: recordingSaved && hasPlayableAudio)
        commit(userMessage: message)

        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            try? await self.sleepClock.sleep(for: hasPlayableAudio ? self.failureRecoveryDelay : .seconds(2.8))
            guard !Task.isCancelled,
                  self.generation == gen,
                  self.session?.state == .failed
            else { return }
            await self.transition(from: .recoveryTimeout)
        }
    }

    private func makeResult() -> VoiceTranscriptResult? {
        let original = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        let polished = polishedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? original
        return VoiceTranscriptResult(
            original: original,
            polished: polished,
            polishChanged: polishChanged,
            polishStatus: polishStatus
        )
    }

    // MARK: - Timeout watchdog

    private func startMaxSessionWatchdog(caps: SpeechCapabilities) {
        maxSessionTask?.cancel()
        let deadline = caps.timeouts.maxSession - caps.timeouts.finalizeSettle
        guard deadline > .zero else {
            // Server spec abnormal: give up the client's proactive finalization; the server's maxSession hard limit is the fallback
            return
        }
        maxSessionTask = Task { [weak self] in
            guard let self else { return }
            try? await self.sleepClock.sleep(for: deadline)
            guard !Task.isCancelled else { return }
            await self.transition(from: .maxSessionDeadline)
        }
    }

    /// settle margin: this side's timer starts earlier than the server closes the window (finalize in flight), plus the transport time of
    /// the closed frame being sent down. The two caps parameters (finalizeSettle + polish) are server-side budgets, see
    /// docs/modules/VoiceInput/capture-settlement.md "Timeout budget".
    private static let settleWatchdogMargin: Duration = .seconds(5)

    /// Whole-finalizing budget, armed on entering finalizing: covers pump draining, finalize sending
    /// and waiting for server finalization. Budget = the sum of the server's finalizeSettle + polish finalization windows:
    /// the polish tail of a healthy session can exceed a single finalizeSettle window, and timing by it alone would kill slow but healthy sessions early.
    private func startSettleWatchdog() {
        settleTask?.cancel()
        // Default fallback aligned with the server config.go defaults (only used in the window where caps are not loaded).
        let finalizeSettle = currentTimeouts?.finalizeSettle ?? .seconds(8)
        let polish = currentTimeouts?.polish ?? .seconds(12)
        settleTask = Task { [weak self] in
            guard let self else { return }
            try? await self.sleepClock.sleep(for: finalizeSettle + polish + Self.settleWatchdogMargin)
            guard !Task.isCancelled, self.session?.state == .finalizing else { return }
            await self.transition(from: .settleTimeout)
        }
    }

    // MARK: - Dead-link probe (hint signal)

    private static let linkProbeInterval: Duration = .seconds(1)
    /// Number of consecutive unsatisfied confirmations: absorbs the momentary path jitter of a network switch (Wi-Fi↔wired),
    /// detection to settlement takes about 2-3s.
    private static let linkProbeConfirmations = 2

    /// Poll the network path during finalizing: NWPath unsatisfied only says the local egress path is gone
    /// (it cannot see an upstream black hole), so it is only a hint to speed up settlement and the timeout budgets remain the fallback.
    /// notReady passes (a false kill costs more than a miss, same criterion as the class A precheck); no probing in the recording phase,
    /// keeping the class B silent semantics (capture-settlement.md "Failure classification").
    private func startLinkProbe() {
        guard let source = networkInterfaceStatus else { return }
        linkProbeTask?.cancel()
        linkProbeTask = Task { [weak self] in
            var consecutiveUnsatisfied = 0
            while let self, !Task.isCancelled {
                try? await self.sleepClock.sleep(for: Self.linkProbeInterval)
                guard !Task.isCancelled else { return }
                guard let status = try? await source.currentStatus() else { continue }
                if status == .unsatisfied {
                    consecutiveUnsatisfied += 1
                    if consecutiveUnsatisfied >= Self.linkProbeConfirmations {
                        await self.transition(from: .linkUnsatisfied)
                        return
                    }
                } else {
                    consecutiveUnsatisfied = 0
                }
            }
        }
    }

    private func transitionLinkUnsatisfied() async {
        guard session?.state == .finalizing else { return }
        confirmedLocalNetworkUnavailable = true
        await fail(.networkUnavailable)
    }

    // MARK: - Cleanup

    private func teardown() async {
        sessionTask?.cancel()
        audioTask?.cancel()
        latchTimerTask?.cancel()
        maxSessionTask?.cancel()
        settleTask?.cancel()
        linkProbeTask?.cancel()
        screenLineTask?.cancel()
        sessionTask = nil
        audioTask = nil
        latchTimerTask = nil
        maxSessionTask = nil
        settleTask = nil
        linkProbeTask = nil
        screenLineTask = nil

        await captureLine.reset()
        if let client = activeClient {
            await client.close()
            activeClient = nil
        }
        await transcriptTargetCapturer?.clearCapturedTarget()
    }

    // MARK: - Snapshot commit

    private func commit() {
        guard let session else { return }
        delegate?.captureRunnerDidPublish(
            VoiceSessionSnapshot(state: session.state, pushToTalkMode: session.pushToTalkMode, userMessage: nil)
        )
    }

    private func commit(state: VoiceSessionState) {
        session?.state = state
        commit()
    }

    private func commit(userMessage: UserFacingMessage) {
        guard let session else { return }
        delegate?.captureRunnerDidPublish(
            VoiceSessionSnapshot(state: session.state, pushToTalkMode: session.pushToTalkMode, userMessage: userMessage)
        )
    }

    private func commitIdle(userMessage: UserFacingMessage?) {
        delegate?.captureRunnerDidPublish(
            VoiceSessionSnapshot(state: .idle, pushToTalkMode: nil, userMessage: userMessage)
        )
    }

    // MARK: - Transition sub-actions

    private func transitionSessionStarted(client: any SpeechSessionClient, endRequestedBeforeReady: Bool) async {
        guard canContinueSessionHandshake else { return }
        guard let stream = captureLine.stream else {
            await fail(.internalError)
            return
        }

        activeClient = client
        if endRequestedBeforeReady {
            // The tutorial path keeps the capture and the connecting state before the handshake completes, and briefly passes through recording once ready
            // before finalizing (the observable state sequence matches the tutorial's delayed mic stop). On the other paths finalizing was already entered at stop,
            // and it must not bounce back to recording just to start the send pump.
            if session?.state == .connecting {
                commit(state: .recording)
            }
            startAudioPump(gen: generation, stream: stream, client: client)
            self.endRequestedBeforeReady = false
            await drainAndFinalize(client: client)
        } else {
            commit(state: .recording)
            startAudioPump(gen: generation, stream: stream, client: client)
        }
    }

    private var canContinueSessionHandshake: Bool {
        guard let session else { return false }
        return session.state == .connecting ||
            (session.state == .finalizing && endRequestedBeforeReady)
    }

    private func transitionLatchTimerFired() {
        guard let session,
              Self.usesTapHoldSemantics(session.source),
              session.pushToTalkMode == nil,
              session.state == .preparing || session.state == .connecting || session.state == .recording
        else { return }
        self.session?.pushToTalkMode = .hold
        commit()
    }

    private func transitionAudioPumpEnded() async {
        guard let session, session.state == .recording else { return }
        // captureEndExpected true = drain has awaited this pump ending; this is the finalization path and does not count as abnormal.
        if captureLine.captureEndExpected { return }
        audioTask = nil
        await fail(.internalError, retainInterruptedCapture: true, captureInterrupted: true)
    }

    private func transitionServerFinal(_ text: String) {
        guard let session, session.state == .recording || session.state == .finalizing else { return }
        finalText = finalText.isEmpty ? text : finalText + " " + text
    }

    private func transitionServerPolishDone(_ polished: String, changed: Bool, status: VoicePolishStatus, errorCode: String?) {
        guard let session, session.state == .recording || session.state == .finalizing else { return }
        polishedText = polished
        polishChanged = changed
        polishStatus = status
        polishErrorCode = errorCode
        // A polish failure is a degraded delivery the user does not notice: leave an error-level trace (visible in release) carrying sessionId +
        // the server errorCode, so this one entry locates the server-side polish:failed incident across both ends.
        if status == .failed {
            logHandler(
                "polish failed sessionId=\(serverSessionID ?? "-") errorCode=\(errorCode ?? "-")",
                .error
            )
        }
        // Server polish truth trace: the trace summary records only metering (status / accepted candidate count / line count), not original text;
        // trace absent = release build (contextTrace not requested) or the server did not send it back.
        var summary = "server polish done status=\(status.rawValue) changed=\(changed)"
        if let errorCode {
            summary += " errorCode=\(errorCode)"
        }
        logHandler(summary, .debug)
    }

    private func transitionServerError(code: String, message: String, fatal: Bool) async {
        guard let session else { return }
        let failure = mapServerFailure(code: code, message: message)
        if fatal {
            // noSpeech: the server has proven there is no speech in progress, so stop the mic and settle immediately;
            // finalizing: the user has already stopped, there is nothing to protect, so settle immediately without pointless waiting;
            // other fatals during recording are class B — only mark; recording continues and stays quiet meanwhile.
            if failure.isNoSpeechVerdict || session.state == .finalizing {
                await fail(failure)
            } else {
                await markConnectionFailure(failure)
            }
            return
        }
        // non-fatal hints (WS_AUDIO_IDLE etc.) are shown only in recording; ignored in finalizing.
        // Server hint signals also go to the log (warning), so they do not appear only in the UI with no trace in the log stream.
        logHandler("server hint code=\(code) message=\(message)", .warning)
        if code == "WS_AUDIO_IDLE", session.state == .recording {
            commit(userMessage: Self.userMessage(key: "voice.hint.audioIdle"))
        }
    }

    private func transitionServerClosed() async {
        guard let session else { return }
        switch session.state {
        case .finalizing:
            // Completion boundary: recording has stopped and the text is complete, deliver immediately
            await completeSession(gen: generation)
        case .recording:
            // closed only marks: no interruption or prompt while speech is in progress (quiet meanwhile); when the user stops, settle with the
            // recognition-interrupted outcome — no text pasted; the first-half text and the full recording are filed
            recognitionInterruptedMark = true
            logHandler("server closed during recording; marked recognition-interrupted sessionId=\(serverSessionID ?? "-")", .warning)
        default:
            break
        }
    }

    private func transitionServerStreamEnded() async {
        guard let session, session.state == .recording || session.state == .finalizing else { return }
        if session.state == .recording {
            // Disconnected mid-transfer: class B marker, recording continues (the pump tolerates a dead connection chunk by chunk, so the recording side-channel is not interrupted)
            await markConnectionFailure(.connectionFailed)
        } else {
            await fail(.connectionFailed)
        }
    }

    /// Class B marker: only recorded, does not interrupt recording, stays quiet (no prompt); when the user has already stopped (finalizing)
    /// no longer delay, settle by the marker immediately. When a recognition-interrupted marker already exists the outcome goes to it first.
    private func markConnectionFailure(_ failure: SpeechFailure) async {
        if pendingConnectionFailure == nil {
            pendingConnectionFailure = failure
        }
        logHandler("connection failure marked (deferred settlement) failure=\(failure)", .warning)
        guard recognitionInterruptedMark == false,
              session?.state == .finalizing
        else { return }
        await fail(pendingConnectionFailure ?? failure, retainInterruptedCapture: true)
    }

    private func transitionSettleTimeout() async {
        guard session?.state == .finalizing else { return }
        // Attribution split in two: finalize frame not delivered = drain/send stuck on a dead link → connection failure;
        // delivered but no finalization arrives = server finalization lost (typical symptom of final/polishDone lost) → recognition timeout.
        await fail(finalizeFrameSent ? .finalizeTimeout : .connectionFailed)
    }

    private func transitionRecoveryTimeout() {
        guard let session, session.state == .failed else { return }
        self.session = nil
        commitIdle(userMessage: nil)
    }

    // MARK: - Session parameters and error mapping

    private func mapCapabilitiesFailure(_ error: Error) -> SpeechFailure {
        if let capsError = error as? SpeechCapabilitiesError {
            switch capsError {
            case .server(let code, let message):
                return .server(code: code, message: message)
            case .invalidResponse:
                return .internalError
            }
        }
        // Auth domain error: the AuthTokenSource boundary should throw AuthTokenError;
        // the runner is unaware of storage or transport implementations such as UserDefaults / Keychain / HTTP.
        if let authError = error as? AuthTokenError {
            return mapAuthTokenFailure(authError)
        }
        return mapTransportFailure(error)
    }

    private func mapStartFailure(_ error: Error) -> SpeechFailure {
        if let startError = error as? SpeechSessionStartError {
            switch startError {
            case .server(let code, let message):
                return .server(code: code, message: message)
            case .connectionFailed, .handshakeTimeout, .connectionLost, .closedBeforeOpened:
                return .connectionFailed
            case .internalError:
                return .internalError
            }
        }
        if let authError = error as? AuthTokenError {
            return mapAuthTokenFailure(authError)
        }
        return mapTransportFailure(error)
    }

    private func mapServerFailure(code: String, message: String) -> SpeechFailure {
        .server(code: code, message: message)
    }

    private func mapTransportFailure(_ error: Error) -> SpeechFailure {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                confirmedLocalNetworkUnavailable = true
                return .networkUnavailable
            case .networkConnectionLost, .dataNotAllowed:
                return .networkUnavailable
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut:
                return .connectionFailed
            default:
                return .connectionFailed
            }
        }
        return .internalError
    }

    private func mapAuthTokenFailure(_ error: AuthTokenError) -> SpeechFailure {
        switch error {
        case .notAuthenticated:
            return .server(code: "AUTH_UNAUTHORIZED", message: "login required")
        case .sessionInvalidated(let code):
            let normalizedCode = code.isEmpty ? "AUTH_REFRESH_INVALID" : code
            return .server(code: normalizedCode, message: code)
        case .refreshFailed:
            return .internalError
        }
    }

    // MARK: - Copy mapping

    private static func usesTapHoldSemantics(_ source: PhysicalControlSourceKind) -> Bool {
        source == .screen
    }

    private func failureMessage(
        for failure: SpeechFailure,
        recordingSaved: Bool,
        captureInterrupted: Bool = false
    ) -> UserFacingMessage {
        if failure == .permissionDenied { return Self.userMessage(key: "microphonePermissionRequired") }
        if failure == .loginRequired { return Self.userMessage(key: "voice.error.signInOrConnectSpeech") }
        if case .server(let code, _) = failure,
           ["AUTH_TOKEN_EXPIRED", "AUTH_TOKEN_INVALID", "AUTH_UNAUTHORIZED", "AUTH_REFRESH_INVALID"].contains(code) {
            return Self.userMessage(key: "voice.error.requiresLogin")
        }
        if case .server(let code, _) = failure, let message = Self.speechPluginMessage(code: code, recordingSaved: recordingSaved) {
            return message
        }
        if captureInterrupted {
            return recordingSaved ? Self.userMessage(key: "voice.error.deviceDisconnectedSaved")
                : Self.userMessage(key: "voice.error.deviceDisconnected")
        }
        if failure == .networkUnavailable, confirmedLocalNetworkUnavailable {
            return recordingSaved ? Self.userMessage(key: "voice.error.networkUnavailableSaved")
                : Self.userMessage(key: "voice.error.networkUnavailable")
        }
        if failure.isNoSpeechVerdict { return Self.userMessage(key: "voice.error.noAudioInput") }
        return recordingSaved ? Self.userMessage(key: "voice.error.recordingSaved")
            : Self.userMessage(key: "voice.error.internal")
    }

    /// Errors on the speech-plugin path: point to the one thing the user can fix (selection, configuration, key, network, quota, the plugin itself).
    private static func speechPluginMessage(code: String, recordingSaved: Bool) -> UserFacingMessage? {
        switch code {
        case SpeechPluginErrorCode.notConfigured:
            return userMessage(key: "voice.error.customNotConfigured")
        case SpeechPluginErrorCode.apiKeyUnreadable:
            return userMessage(key: "voice.error.customKeyUnreadable")
        case SpeechPluginErrorCode.networkUnavailable:
            return recordingSaved ? userMessage(key: "voice.error.networkUnavailableSaved")
                : userMessage(key: "voice.error.networkUnavailable")
        case SpeechPluginErrorCode.unreachable:
            return recordingSaved ? userMessage(key: "voice.error.customUnreachableSaved")
                : userMessage(key: "voice.error.customUnreachable")
        case SpeechPluginErrorCode.unauthorized:
            return userMessage(key: "voice.error.customUnauthorized")
        case SpeechPluginErrorCode.quotaExceeded:
            return userMessage(key: "voice.error.customQuotaExceeded")
        case SpeechPluginErrorCode.commandUnavailable:
            return userMessage(key: "voice.error.customCommandUnavailable")
        case SpeechPluginErrorCode.pluginUnavailable:
            return userMessage(key: "voice.error.customPluginUnavailable")
        case SpeechPluginErrorCode.commandFailed:
            return recordingSaved ? userMessage(key: "voice.error.customCommandFailedSaved")
                : userMessage(key: "voice.error.customCommandFailed")
        default:
            return nil
        }
    }

    private static func userMessage(key: String) -> UserFacingMessage {
        UserFacingMessage(key: key)
    }

    private func isCurrent(_ gen: Int) -> Bool {
        gen == generation
    }
}
