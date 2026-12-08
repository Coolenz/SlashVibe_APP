import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// Monitoring data-plane component bundle for a single provider: the consent switch starts and stops each bundle as a whole —
/// off = stop reading sources, collect existing session cards, stop that provider's dedicated IPC / quota parts (that
/// agent is not monitored); consumer wiring (`attachConsumers`) is independent of consent and is also prepared in the off state
/// (consumer first, then producer, so a stream flows as soon as it is turned on).
struct ProviderDataPlane {
    let provider: String
    let product: AgentProduct
    let persistedIngress: any PersistedSessionOwner
    let manifestSources: [any SessionManifestSourceOwner]
    /// Viewed-signal source (may be the same implementation as the manifest owner; activate is idempotent).
    let viewedSources: [any SessionViewedSource & MonitoringLifecycle]
    let evidenceOwner: any LivenessEvidenceOwner
    let scanner: SessionLivenessScanner
    let attachConsumers: @Sendable () async -> Void
    let activateExtras: @Sendable () async -> Void
    let deactivateExtras: @Sendable () async -> Void
    let shutdownExtras: @Sendable () async -> Void
    /// Read-only source (Grok Bot): has no hook and does not enter the consent set; its own switch decides start and stop; nil = follow the consent set.
    var readOnlySwitch: (@MainActor () -> Bool)? = nil

    @MainActor
    func isEnabled(consented: Set<String>) -> Bool {
        readOnlySwitch?() ?? consented.contains(provider)
    }
}

/// Start/stop orchestration of the Agent monitoring pipeline: the launch gate starts it, suspends and resumes it while the onboarding
/// guide is run again, and ends it at exit.
///
/// Lifecycle invariant: `start()` / `resume` must first prepare the downstream consumer / coordinator, then start the
/// upstream producer; `suspend()` / `shutdown()` do the reverse, stopping the producer first, then the downstream.
/// Data already in the event stream must be drained gracefully and not dropped because of a pause; otherwise Infrastructure's
/// read cursor would run ahead of the Application Registry. The diagnostics stream only consumes the event stream and stays resident across suspend.
///
/// The provider data plane starts and stops by consent (monitoring switch = that agent's master monitoring switch):
/// `start()` activates only the consented planes; consent changes at runtime are applied incrementally
/// through `applyConsent`; on close, existing session cards of that provider are collected with synthesized ended.
@MainActor
final class AgentMonitoringRuntime {
    let monitorCoordinator: AgentMonitorCoordinator
    let hookInstaller: HookInstaller
    private let hookIntegration: HookIntegrationStore
    private let planes: [ProviderDataPlane]
    private let agentReadTickEngine: AgentReadTickEngine
    private let tokenWidgetRuntime: TokenWidgetRuntimeCoordinator
    private let monitorIngress: AgentMonitorBridgeIngress
    private let monitorTransport: HookTransport
    private let sessionViewedOutlet: SessionViewedFanout
    private let islandUnreadTracker: IslandUnreadTracker
    private let sessionTokenUsageTracker: SessionTokenUsageTracker
    private let agentQuotaCoordinator: AgentQuotaCoordinator
    private let completionAdapter: CompletionNotificationAdapter
    private let islandOverlay: any AgentIslandLifecycle

    private var isStarted = false
    private var isTerminated = false
    private var lifecycleGeneration: UInt64 = 0
    /// Currently activated planes (set of provider ids): suspend clears them all, applyConsent maintains them incrementally.
    private var activePlaneIDs: Set<String> = []
    /// Activation self-heal cooldown: didBecomeActive can fire frequently, and the healthy path probes
    /// `codex --version` every time (spawning a process), so it must not run unthrottled.
    private var lastActivationHookReconcileAt = Date.distantPast
    private static let activationHookReconcileCooldown: TimeInterval = 300
    /// Failure count for hook health patrol self-heal: accumulated within a threshold, and the switch is turned off automatically on reaching it (pure decision in
    /// `HookHealthScanStrikes`; the threshold is 2 — a single failed beat may be transient jitter, and two consecutive failures establish the verdict).
    private var hookHealthStrikes = HookHealthScanStrikes()
    private var isHookHealthPassInFlight = false

    init(
        monitorCoordinator: AgentMonitorCoordinator,
        hookInstaller: HookInstaller,
        hookIntegration: HookIntegrationStore,
        agentReadTickEngine: AgentReadTickEngine,
        tokenWidgetRuntime: TokenWidgetRuntimeCoordinator,
        planes: [ProviderDataPlane],
        monitorIngress: AgentMonitorBridgeIngress,
        monitorTransport: HookTransport,
        sessionViewedOutlet: SessionViewedFanout,
        islandUnreadTracker: IslandUnreadTracker,
        sessionTokenUsageTracker: SessionTokenUsageTracker,
        agentQuotaCoordinator: AgentQuotaCoordinator,
        completionAdapter: CompletionNotificationAdapter,
        islandOverlay: any AgentIslandLifecycle
    ) {
        self.monitorCoordinator = monitorCoordinator
        self.hookInstaller = hookInstaller
        self.hookIntegration = hookIntegration
        self.agentReadTickEngine = agentReadTickEngine
        self.tokenWidgetRuntime = tokenWidgetRuntime
        precondition(
            Set(planes.map(\.provider)).count == planes.count,
            "duplicate provider id in monitoring planes"
        )
        precondition(
            Set(planes.map(\.product)).count == planes.count,
            "duplicate product in monitoring planes"
        )
        self.planes = planes
        self.monitorIngress = monitorIngress
        self.monitorTransport = monitorTransport
        self.sessionViewedOutlet = sessionViewedOutlet
        self.islandUnreadTracker = islandUnreadTracker
        self.sessionTokenUsageTracker = sessionTokenUsageTracker
        self.agentQuotaCoordinator = agentQuotaCoordinator
        self.completionAdapter = completionAdapter
        self.islandOverlay = islandOverlay

        startDiagnosticConsumers()
    }

    func start() async {
        guard !isStarted, !isTerminated else { return }
        isStarted = true
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration

        guard await continueOrSuspend(generation) else { return }

        // Consent-driven hook repair (health check → reconcile): covers only providers
        // whose switch the user turned on; if none are on, nothing is installed or repaired (no consent = do not touch user config).
        let consented = hookIntegration.enabledProviders
        await tokenWidgetRuntime.applyConsent(Self.widgetProviders(consented))
        await tokenWidgetRuntime.refresh(forceRefresh: true)
        if !consented.isEmpty {
            let report = await hookInstaller.startupHealthCheck(consentedProviders: consented)
            guard await continueOrSuspend(generation) else { return }
            await reconcileReportLoggingFailures(report)
        }

        guard await continueOrSuspend(generation) else { return }

        // The viewed-signal outlet and the Island debug synthesizer start before all input producers:
        // the completion notification stream has no buffered replay, and the viewed stream buffers bufferingNewest(64) —
        // late subscribers drop events either way (consumer first, then producer). The token derivation consumer and the
        // quota reduction coordinator go first in the same batch: someone must receive the manifest cold-start batch.
        await sessionViewedOutlet.activate()
        islandUnreadTracker.activate()
        // Consent lands on the tracker before activate: deviations from switches changed during suspend are
        // aligned here, and later manifest consumption filters by the new set.
        await sessionTokenUsageTracker.applyConsent(consented)
        await sessionTokenUsageTracker.activate()
        await agentQuotaCoordinator.activate()

        // Provider data plane: consumer wiring is unconditional (prepared even in the off state), and the producer starts
        // only the consented providers according to consent.
        for plane in planes {
            guard await continueOrSuspend(generation) else { return }
            await plane.attachConsumers()
            if plane.isEnabled(consented: consented) {
                await activatePlane(plane)
            }
        }

        // The tick engine starts after all owners and drives tail reads and TTL reconciliation.
        guard await continueOrSuspend(generation) else { return }
        agentReadTickEngine.activate()
        // First inject the coordinator (weak reference), then subscribe to transport frames, and finally start the socket listener.
        guard await continueOrSuspend(generation) else { return }
        await monitorIngress.attach(monitorCoordinator)
        guard await continueOrSuspend(generation) else { return }
        await monitorIngress.attach(monitorTransport)
        guard await continueOrSuspend(generation) else { return }
        await monitorTransport.activate()

        // Island starts consuming snapshots after the monitor attaches.
        guard await continueOrSuspend(generation) else { return }
        islandOverlay.activate()
    }

    /// Gate deactivation: stop all external activity but keep the reusable event stream and coordinator.
    func suspend() async {
        guard isStarted else { return }
        isStarted = false
        lifecycleGeneration &+= 1

        // Island is a read-only presentation; hiding it first does not affect draining the observation pipeline.
        islandOverlay.deactivate()
        // The debug unread synthesizer is deactivated in the same phase as Island: stop input consumption and clear unread.
        islandUnreadTracker.deactivate()

        // Reverse shutdown: the per-provider data planes stop as a whole (producer → manifest source → ingress consumption,
        // mirroring startup; planes that were not activated are skipped), then stop the shared engine and transport.
        for plane in planes.reversed() {
            await deactivatePlane(plane)
        }
        await agentReadTickEngine.deactivate()
        await monitorTransport.deactivate()
        let removedRouteIDs = await monitorIngress.deactivate()

        // The writeback coordinator has cleared its handles; degrade pending writeBack to sourceOnly to avoid, after re-login,
        // the drift of "button still visible but submit necessarily routeUnavailable".
        await monitorCoordinator.invalidateRoutes(removedRouteIDs)
    }

    /// Process exit path: permanently ends the outward event streams. Reactivation must not call this method again.
    func shutdown() async {
        await suspend()
        isTerminated = true
        // First finish all producer streams, then reclaim their long-lived consumers. Otherwise
        // an AsyncStream consumer may wait on a stream that never ends during terminal stop.
        for plane in planes {
            await shutdownPlane(plane)
        }
        await agentReadTickEngine.shutdown()
        await monitorTransport.shutdown()
        // Producer has finished: the for-await of the consumers below can wind down deterministically.
        await agentQuotaCoordinator.shutdown()
        await monitorIngress.shutdown()
        await monitorCoordinator.shutdown()
        await sessionViewedOutlet.shutdown()
        await sessionTokenUsageTracker.shutdown()
    }

    // MARK: - provider data plane (consent-driven)

    /// A consent change lands on the data plane (the settings switch / patrol auto-off both go through here): on = full-chain
    /// activation of that provider, off = stop the source and collect existing session cards (synthesized ended takes the reducer's same
    /// exit — remove Presence, drain pending routes). The token accounting plane stops first through the same funnel
    /// (follow-read release + manifest admission filter), then the plane. Idempotent: unchanged planes are skipped.
    func applyConsent() async {
        let consented = hookIntegration.enabledProviders
        await tokenWidgetRuntime.applyConsent(Self.widgetProviders(consented))
        guard isStarted, !isTerminated else { return }
        await sessionTokenUsageTracker.applyConsent(consented)
        for plane in planes {
            if plane.isEnabled(consented: consented) {
                await activatePlane(plane)
            } else {
                await deactivatePlane(plane)
                await endTrackedSessions(product: plane.product)
            }
        }
        await tokenWidgetRuntime.refresh(forceRefresh: true)
    }

    private static func widgetProviders(_ consented: Set<String>) -> Set<TokenWidgetProvider> {
        Set(consented.compactMap(TokenWidgetProvider.init(rawValue:)))
    }

    /// Collect cards when a provider is turned off: send ended to all present sessions of that product. directEvent
    /// evidence makes the end take effect definitively (remove Presence, record source-side end, drain routes).
    private func endTrackedSessions(product: AgentProduct) async {
        guard let snapshot = await monitorCoordinator.latestSnapshot() else { return }
        let now = Date()
        let endings = snapshot.presences
            .filter { $0.key.product == product }
            .map { key, _ in
                AgentObservation(
                    sessionID: key, occurredAt: now, observedAt: now,
                    evidence: .directEvent, payload: .session(.ended)
                )
            }
        guard !endings.isEmpty else { return }
        await monitorCoordinator.ingest(endings)
    }

    /// Activation order mirrors suspend: ingress (producer) → scanner → manifest source → evidence
    /// owner → provider-specific extras (IPC lane, quota source).
    private func activatePlane(_ plane: ProviderDataPlane) async {
        guard !activePlaneIDs.contains(plane.provider) else { return }
        activePlaneIDs.insert(plane.provider)
        await plane.persistedIngress.activate()
        await plane.scanner.activate()
        for source in plane.manifestSources {
            await source.activate()
        }
        await plane.evidenceOwner.activate()
        for source in plane.viewedSources {
            await source.activate()
        }
        await plane.activateExtras()
    }

    private func deactivatePlane(_ plane: ProviderDataPlane) async {
        guard activePlaneIDs.contains(plane.provider) else { return }
        activePlaneIDs.remove(plane.provider)
        await plane.deactivateExtras()
        for source in plane.viewedSources {
            await source.deactivate()
        }
        await plane.evidenceOwner.deactivate()
        for source in plane.manifestSources {
            await source.deactivate()
        }
        await plane.scanner.deactivate()
        await plane.persistedIngress.deactivate()
    }

    private func shutdownPlane(_ plane: ProviderDataPlane) async {
        await plane.shutdownExtras()
        for source in plane.viewedSources {
            await source.shutdown()
        }
        await plane.evidenceOwner.shutdown()
        for source in plane.manifestSources {
            await source.shutdown()
        }
        await plane.persistedIngress.shutdown()
    }

    /// Immediate liveness probe on app activation (without waiting for the engine beat): directly drives the **activated** planes' evidence
    /// owner `probeOnce()` (actor-serialized, mutually exclusive with beat ticks; repeated rounds are backstopped by the reducer's
    /// monotonic checkedAt guard; a disabled provider's owner idles itself via its internal isStarted guard).
    /// The trigger is written to the debug log with its trigger source — the immediate probe, the beat tick, and the two immediate paths are distinguishable
    /// in black-box logs. Island peek open is the other direct-drive path (`AgentMonitoringRuntimeComposition`); it asks every registered
    /// agent and reports how many it asked, this path asks the running planes and reports how many run.
    func probeLivenessNow() async {
        let activePlanes = planes.filter { activePlaneIDs.contains($0.provider) }
        SlashVibeLog.log(
            "liveness.probe immediate source=appActivation active=\(activePlanes.count)",
            category: .agent,
            level: .debug
        )
        for plane in activePlanes {
            await plane.evidenceOwner.probeOnce()
        }
    }

    // MARK: - hook health patrol

    /// Consent-driven hook self-heal on app activation (didBecomeActive): third-party tools may rewrite a
    /// provider's config at any time (wiping the managed group wholesale; inserting before the group index also invalidates
    /// already-written trust entries), so an app that stays resident for days cannot wait for the next launch to repair.
    /// Shares the same idempotent chain as the tick patrol, with cooldown throttling.
    func reconcileHooksOnActivation() async {
        guard isStarted, !isTerminated else { return }
        let now = Date()
        guard now.timeIntervalSince(lastActivationHookReconcileAt) >= Self.activationHookReconcileCooldown else {
            return
        }
        lastActivationHookReconcileAt = now

        await runHookHealthPass()
    }

    /// Hook health patrol (the idempotent chain shared by tick / activation): healthy changes nothing (no relay redeploy;
    /// binary version sync belongs to the startup path); CLI not installed (providerNotPresent) is likewise a steady state —
    /// no self-heal, no failure count, and the bootstrap branch installs automatically once the config directory appears; drift is self-healed first
    /// then rechecked, and two consecutive unfixable beats automatically turn off the switch per the user's ruling — the switch state is the user-visible signal,
    /// with no separate reminder. The healthy beat is a pure file read (manifest + provider config + trust comparison);
    /// `codex --version` appears only during drift repair, so it can be mounted at high frequency with low overhead.
    func runHookHealthPass() async {
        guard isStarted, !isTerminated, !isHookHealthPassInFlight else { return }
        isHookHealthPassInFlight = true
        defer { isHookHealthPassInFlight = false }

        let consented = hookIntegration.enabledProviders
        guard !consented.isEmpty else {
            hookHealthStrikes.removeAll()
            return
        }

        let initial = await hookInstaller.startupHealthCheck(consentedProviders: consented)
        if initial.entries.allSatisfy({ isSteadyHookStatus($0.status) }) {
            hookHealthStrikes.removeAll()
            return
        }

        do {
            try await hookInstaller.reconcileHealthReport(initial)
        } catch {
            // A self-heal failure does not interrupt: the recheck result is the basis for the strike count (reconcile may partially succeed).
            SlashVibeLog.log(
                "hook health self-heal failed: \(error)",
                category: .agent,
                level: .warning
            )
        }

        let after = await hookInstaller.startupHealthCheck(consentedProviders: consented)
        let stillUnhealthy = after.entries
            .filter { !isSteadyHookStatus($0.status) }
            .map(\.provider)
        for provider in hookHealthStrikes.recordUnhealthy(providers: stillUnhealthy) {
            hookIntegration.autoDisable(providerNamed: provider)
            SlashVibeLog.log(
                "hook health auto-disabled provider=\(provider)",
                category: .agent,
                level: .warning
            )
        }
    }

    /// Patrol steady state: healthy and "CLI not installed" both need no self-heal and no failure count; only drift and
    /// providerNotInstalled (config wiped) enter the self-heal chain.
    private func isSteadyHookStatus(_ status: HookHealthInspector.Report.Status) -> Bool {
        switch status {
        case .healthy, .providerNotPresent: return true
        case .drift, .providerNotInstalled: return false
        }
    }

    private func reconcileReportLoggingFailures(_ report: HookHealthInspector.Report) async {
        do {
            try await hookInstaller.reconcileHealthReport(report)
        } catch {
            // An install failure (e.g. config directory not writable) must not be silent: monitoring will not work at all, so the field needs a log to check.
            SlashVibeLog.log(
                "hook install/reconcile failed: \(error)",
                category: .agent,
                level: .error
            )
        }
    }

    private func canContinue(_ generation: UInt64) -> Bool {
        !Task.isCancelled && isStarted && !isTerminated && lifecycleGeneration == generation
    }

    /// When a start is deactivated during an await, immediately take the same compensating deactivation path so that side effects of the already-completed
    /// attach/activate do not linger into the next activation.
    private func continueOrSuspend(_ generation: UInt64) async -> Bool {
        guard canContinue(generation) else {
            await suspend()
            return false
        }
        return true
    }

    /// Pure log diagnostics stream: mounted once at construction, not removed by stop (when the event source stops the stream goes quiet by itself), and repeated start does not mount again.
    private func startDiagnosticConsumers() {
        // completion stream: debug-level logging to verify the end-to-end data flow.
        // Do not subscribe to the full snapshot stream — each snapshot publishes a ~10KB summary, and the summary embeds the whole transcription text.
        Task { @MainActor [completionAdapter] in
            let events = await completionAdapter.makeEventsStream()
            for await event in events {
                switch event {
                case .upsert(let presence):
                    let turnID = presence.currentMainTurn?.id.turnKey ?? "nil"
                    SlashVibeLog.log(
                        "completion.upsert session=\(presence.id.product) turn=\(String(turnID.prefix(12)))",
                        category: .agent,
                        level: .debug
                    )
                case .remove(let turnID):
                    SlashVibeLog.log(
                        "completion.remove turn=\(String(turnID.turnKey.prefix(12)))",
                        category: .agent,
                        level: .debug
                    )
                }
            }
        }

        // Rejected-frame diagnostics stream: when the adapter rejects a whole frame it carries only frameID + reason (no raw payload),
        // written to the agent log. Without this consumer rejected frames are completely silent and field troubleshooting has nowhere to start.
        Task { @MainActor [monitorIngress] in
            let rejections = await monitorIngress.rejections
            for await rejection in rejections {
                SlashVibeLog.log(
                    "ingress.rejected frame=\(String(rejection.frameID.prefix(8))) reason=\(rejection.reason)",
                    category: .agent,
                    level: .warning
                )
            }
        }

        // Hook lane yield diagnostics stream: field evidence for codex-yielded sessions' blocking approvals
        // (surface=gui / cli(auto) / unknown=pre-registration race window), an observation point for real-device verification
        // and verification monitoring; the unknown share is the race-window hit rate.
        Task { @MainActor [monitorIngress] in
            let events = await monitorIngress.yieldEvents
            for await event in events {
                SlashVibeLog.log(
                    "hookLane.yielded session=\(event.sessionID.product)/\(String(event.sessionID.productSessionID.prefix(12))) surface=\(event.surface) requests=\(event.requestKeys.map { String($0.prefix(20)) })",
                    category: .agent,
                    level: .info
                )
            }
        }

        // Writeback chain diagnostics stream: stage results from island submit → writebackPort.
        // Aligned across three layers with the island entry log and the transport write-out log, to locate the "click does nothing" breakpoint.
        Task { @MainActor [monitorCoordinator] in
            let events = await monitorCoordinator.writebackEvents
            for await event in events {
                let level: LogLevel = (event.stage == .submitted) ? .debug : .warning
                SlashVibeLog.log(
                    "writeback.\(event.stage) kind=\(event.kind) request=\(String(event.requestKey.prefix(20)))",
                    category: .agent,
                    level: level
                )
            }
        }
    }
}
