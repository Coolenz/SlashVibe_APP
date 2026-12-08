import AppKit
import SlashVibeDeviceProtocols
import Combine
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// Runtime startup gate: the single start and stop entry for all OS / network side effects.
///
/// Onboarding incomplete → everything deactivated; onboarding complete → everything activated. Whether signed in does not affect local features (device, Agent monitoring,
/// plugins, dictation chain); only the update check follows `BrowserSignInStore.canCheckForUpdates`: the open-source build does not check,
/// and the official build does not start while signed out and stops on sign-out.
@MainActor
final class RuntimeActivationGate {
    private let credentials: BrowserSignInStore
    private let onboardingState: OnboardingStateStore
    private let launchRole: AppLaunchRole
    private let isVisualPreview: Bool
    private let coordinator: VoiceSessionCoordinator
    private let globalShortcutSource: GlobalShortcutToggleSource
    private let rightCommandSource: GlobalRightCommandPushToTalkSource
    private let rotaryTestSource: GlobalRotaryKeyTestSource
    private let screenRuntimeLifecycle: ScreenRuntimeLifecycle
    private let screenSettingsCoordinator: ScreenSettingsCoordinator
    private let screenFirmwareUpdateCoordinator: ScreenFirmwareUpdateCoordinator
    private let agentMonitoring: AgentMonitoringRuntime
    private let capabilitiesClient: SpeechCapabilitiesClient
    private let transcriptPublisher: FocusedTextTranscriptPublisher
    private let updateRuntime: UpdateRuntime

    private var livenessActivationObserver: NSObjectProtocol?
    private var credentialsCancellable: AnyCancellable?
    private var isActive = false
    private var isUpdateRuntimeRunning = false
    private var isVoicePreviewActive = false
    private var isDeactivating = false
    private var isShuttingDown = false
    private var agentMonitoringStartTask: Task<Void, Never>?
    /// Invalidates async deactivation requests that have not yet entered or are still waiting, so they do not wrongly hit a new round of voice preview / activation.
    private var lifecycleGeneration: UInt64 = 0

    init(
        credentials: BrowserSignInStore,
        onboardingState: OnboardingStateStore,
        launchRole: AppLaunchRole,
        isVisualPreview: Bool = OnboardingVisualPreview.isEnabled,
        coordinator: VoiceSessionCoordinator,
        globalShortcutSource: GlobalShortcutToggleSource,
        rightCommandSource: GlobalRightCommandPushToTalkSource,
        rotaryTestSource: GlobalRotaryKeyTestSource,
        screenRuntimeLifecycle: ScreenRuntimeLifecycle,
        screenSettingsCoordinator: ScreenSettingsCoordinator,
        screenFirmwareUpdateCoordinator: ScreenFirmwareUpdateCoordinator,
        agentMonitoring: AgentMonitoringRuntime,
        capabilitiesClient: SpeechCapabilitiesClient,
        transcriptPublisher: FocusedTextTranscriptPublisher,
        updateRuntime: UpdateRuntime
    ) {
        self.credentials = credentials
        self.onboardingState = onboardingState
        self.launchRole = launchRole
        self.isVisualPreview = isVisualPreview
        self.coordinator = coordinator
        self.globalShortcutSource = globalShortcutSource
        self.rightCommandSource = rightCommandSource
        self.rotaryTestSource = rotaryTestSource
        self.screenRuntimeLifecycle = screenRuntimeLifecycle
        self.screenSettingsCoordinator = screenSettingsCoordinator
        self.screenFirmwareUpdateCoordinator = screenFirmwareUpdateCoordinator
        self.agentMonitoring = agentMonitoring
        self.capabilitiesClient = capabilitiesClient
        self.transcriptPublisher = transcriptPublisher
        self.updateRuntime = updateRuntime

        // BrowserSignInStore / OnboardingStateStore both send manually after state settles, so the sink
        // reads the published value; evaluation is still deferred to the next main tick to avoid the objectWillChange
        // "before change" semantic window.
        credentialsCancellable = credentials.objectWillChange
            .merge(with: onboardingState.objectWillChange)
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.reevaluate()
                }
            }
    }

    /// Re-evaluation entry after state changes such as onboarding completion.
    func reevaluate() {
        // A visual walkthrough must stay inert even for a signed-in, completed account.
        guard !isVisualPreview else { return }
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        if onboardingState.isCompleted {
            activate()
            syncUpdateRuntime()
        } else if !isVoicePreviewActive {
            // Stepping / profile backfill during the onboarding voice preview also triggers re-evaluation, and must not tear down the
            // just-lazily-activated voice preview chain (hotkey + event consumption); leaving the preview is wound down symmetrically by endVoicePreview.
            Task { @MainActor [weak self] in
                guard let self,
                      self.lifecycleGeneration == generation,
                      !self.isVoicePreviewActive else { return }
                await self.performDeactivation(
                    reactivateWhenEligible: true,
                    expectedGeneration: generation
                )
            }
        }
    }

    /// Lazy activation of the voice chain for the onboarding voice-preview step: only the global hotkey + event consumption are turned on (first validation of the real dictation chain),
    /// without touching agent monitoring / hooks — other features still wait for onboarding to complete.
    /// During the preview, real delivery of transcription is suppressed (no external app activation / no clipboard write / no Cmd+V),
    /// and the result is previewed inline inside the onboarding card only.
    func beginTutorialPreview() async {
        guard !isVisualPreview else { return }
        while isDeactivating { await Task.yield() }
        if isActive { await deactivateAll() }
        beginVoicePreview()
    }

    func beginVoicePreview() {
        // When deactivation has entered the async wind-down phase, refuse to start a new voice preview. Otherwise deactivation may already have
        // closed the event sources, and the preview would then start only the coordinator, producing a half-activated chain.
        // The next onboarding state evaluation will try a normal start again.
        guard !isVisualPreview, !isActive, !isVoicePreviewActive, !isDeactivating, !isShuttingDown else { return }
        lifecycleGeneration &+= 1
        isVoicePreviewActive = true
        transcriptPublisher.setDeliverySuppressed(true)
        globalShortcutSource.activate()
        coordinator.start()
        RuntimeBootstrap.start(
            launchRole: launchRole,
            startScreen: {
                self.screenRuntimeLifecycle.start()
                Task { await self.screenSettingsCoordinator.start() }
            }
        )
    }

    func endVoicePreview() {
        guard isVoicePreviewActive else { return }
        isVoicePreviewActive = false
        // Same wind-down contract as deactivateAll: first cancel and discard the in-progress session, then stop routing. When the user leaves midway through the preview
        // by tapping "Continue / Back", recording may still be hanging, and calling stop directly would leave a live session in a
        // dangling state with no event routing, and finalize could then suddenly deliver after suppression is lifted.
        switch coordinator.snapshot.state {
        case .preparing, .connecting, .recording:
            coordinator.cancelCaptureFromOverlay()
        case .idle, .finalizing, .failed:
            break
        }
        coordinator.stop()
        globalShortcutSource.deactivate()
        transcriptPublisher.setDeliverySuppressed(false)
    }

    private func activate() {
        guard !isVisualPreview, !isActive, !isDeactivating, !isShuttingDown else { return }
        lifecycleGeneration &+= 1
        isActive = true
        isVoicePreviewActive = false
        // At the moment onboarding completes it may switch from the voice preview straight into full activation (the preview view has not yet had onDisappear),
        // so explicitly clear suppression to keep the real dictation paste chain usable.
        transcriptPublisher.setDeliverySuppressed(false)
        SlashVibeLog.log("runtime activation: on", category: .ui)

        globalShortcutSource.activate()
        rightCommandSource.activate()
        rotaryTestSource.activate()
        coordinator.start()

        Task {
            await screenFirmwareUpdateCoordinator.refreshActivationStatus()
        }

        RuntimeBootstrap.start(
            launchRole: launchRole,
            startScreen: {
                // The OTA owner lock is acquired before CDC startup, so only the IPC
                // publisher can become the Screen data-plane owner for this process.
                self.screenRuntimeLifecycle.start()
                Task { await self.screenSettingsCoordinator.start() }
            }
        )

        agentMonitoringStartTask = Task { [weak self] in
            guard let self else { return }
            await self.agentMonitoring.start()
        }

        syncUpdateRuntime()

        // App activation (dock / main window click) → immediate liveness probe: when the user returns to the app to look at the list,
        // zombie-round death judgment does not wait for the next 3s tick; the consent-driven hook self-heal also runs (with cooldown),
        // so there is no need to wait for the next launch after a third-party tool rewrites a provider config.
        livenessActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.agentMonitoring.probeLivenessNow()
                await self.agentMonitoring.reconcileHooksOnActivation()
                await self.capabilitiesClient.invalidate()
            }
        }
    }

    /// Gate deactivation: while the onboarding guide is run or is incomplete, stop external side effects, but keep a recoverable runtime.
    func deactivateAll() async {
        guard !isShuttingDown else { return }
        await performDeactivation(
            reactivateWhenEligible: true,
            expectedGeneration: nil
        )
    }

    /// Process exit path: first complete gate deactivation, then permanently end Agent Monitoring's outward streams.
    func shutdownAll() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        await performDeactivation(
            reactivateWhenEligible: false,
            expectedGeneration: nil
        )
        await agentMonitoring.shutdown()
    }

    private func performDeactivation(
        reactivateWhenEligible: Bool,
        expectedGeneration: UInt64?
    ) async {
        // objectWillChange may fire again before an async deactivation completes; wait for the previous round
        // to finish, to avoid interleaving old and new stop orders.
        while isDeactivating {
            await Task.yield()
            guard canBeginDeactivation(expectedGeneration) else { return }
        }
        guard canBeginDeactivation(expectedGeneration) else { return }
        isDeactivating = true
        defer { isDeactivating = false }
        if isVoicePreviewActive, expectedGeneration == nil {
            endVoicePreview()
        } else if isVoicePreviewActive {
            return
        }
        transcriptPublisher.setDeliverySuppressed(false)
        isActive = false
        SlashVibeLog.log("runtime activation: off", category: .ui)

        if let livenessActivationObserver {
            NotificationCenter.default.removeObserver(livenessActivationObserver)
            self.livenessActivationObserver = nil
        }

        // Finish and discard any in-progress dictation first, then stop event consumption.
        switch coordinator.snapshot.state {
        case .preparing, .connecting, .recording:
            coordinator.cancelCaptureFromOverlay()
        case .idle, .finalizing, .failed:
            break
        }
        coordinator.stop()

        guard !isVoicePreviewActive else { return }

        globalShortcutSource.deactivate()
        rightCommandSource.deactivate()
        rotaryTestSource.deactivate()

        // Cancel and wait for start tasks that may still be inside hook health check / ingress attach,
        // to prevent old tasks from bringing up socket, IPC, or quota side effects after the deactivation completes.
        agentMonitoringStartTask?.cancel()
        if let startTask = agentMonitoringStartTask {
            await startTask.value
        }
        agentMonitoringStartTask = nil
        guard !isVoicePreviewActive else { return }
        await agentMonitoring.suspend()
        // Update check and firmware timer arbitration are deactivated symmetrically with the gate (in-progress device writes are not interrupted; see UpdateRuntime.suspend).
        stopUpdateRuntime()
        guard !isVoicePreviewActive else { return }
        await screenSettingsCoordinator.stop()
        await screenRuntimeLifecycle.stop()

        // A quick re-login / onboarding completion may have occurred during deactivation; after all stops complete,
        // re-evaluate with the final state, to avoid interleaving new activation with old deactivation.
        // `activate()` itself refuses to start while deactivation is in progress. All stops are complete here,
        // so release the serial gate first and then restart, to avoid "final state still qualifies" being swallowed by the guard.
        let shouldReactivate = reactivateWhenEligible
            && onboardingState.isCompleted
            && !isShuttingDown
        if shouldReactivate {
            isDeactivating = false
            activate()
        }
    }

    /// While activated, start and stop the update check according to `canCheckForUpdates`; do not report an error when it cannot check.
    private func syncUpdateRuntime() {
        let shouldRun = isActive && credentials.canCheckForUpdates
        guard shouldRun != isUpdateRuntimeRunning else { return }
        isUpdateRuntimeRunning = shouldRun
        if shouldRun { updateRuntime.start() } else { updateRuntime.suspend() }
    }

    private func stopUpdateRuntime() {
        guard isUpdateRuntimeRunning else { return }
        isUpdateRuntimeRunning = false
        updateRuntime.suspend()
    }

    private func canBeginDeactivation(_ expectedGeneration: UInt64?) -> Bool {
        // A scheduled state-driven deactivation must yield to an active preview,
        // because the preview owns a smaller, intentionally independent runtime.
        // An explicit deactivate/shutdown (nil generation), however, must be able
        // to end that preview before tearing down the remaining resources.
        if let expectedGeneration {
            guard !isVoicePreviewActive else { return false }
            return lifecycleGeneration == expectedGeneration
        }
        return true
    }
}
