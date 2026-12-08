import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// The monitoring runtime and the Island that reads it, built from the agent registrations: one plane per agent, started and
/// stopped by consent (design/read-layer.md "Unified admission and lifecycle").
///
/// `make` is the product's. An integration test assembles the runtime alone, on an Island that opens nothing (`makeRuntime`).
@MainActor
enum AgentMonitoringRuntimeComposition {

    struct Result {
        let runtime: AgentMonitoringRuntime
        let islandModel: AgentIslandModel
        let islandOverlay: AgentIslandOverlayController
    }

    static func make(_ monitor: AgentMonitorComposition.Result) -> Result {
        // `CodexRolloutIngress` (Codex.app rollout), `HookTransport` and the like are only constructed;
        // attach / start is brought up by RuntimeActivationGate after onboarding completes.
        let islandUnreadTracker = makeUnreadTracker(monitor)
        let islandModel = makeIslandModel(monitor, unread: islandUnreadTracker)
        let islandOverlay = AgentIslandOverlayController(model: islandModel, defaults: AppPreferenceStore.current)
        let runtime = makeRuntime(
            monitor, islandUnreadTracker: islandUnreadTracker, islandOverlay: islandOverlay)
        return Result(runtime: runtime, islandModel: islandModel, islandOverlay: islandOverlay)
    }

    /// The runtime on an Island the caller supplies: the product's `make` passes the Island it builds, and an integration test one
    /// that opens nothing, because the product's Island opens the simulated device's window.
    static func makeRuntime(
        _ monitor: AgentMonitorComposition.Result,
        islandUnreadTracker: IslandUnreadTracker,
        islandOverlay: any AgentIslandLifecycle
    ) -> AgentMonitoringRuntime {
        // Provider data plane component bundle: the monitoring switch (consent) starts and stops each bundle as a whole.
        let agentMonitoring = AgentMonitoringRuntime(
            monitorCoordinator: monitor.coordinator,
            hookInstaller: monitor.hookInstaller,
            hookIntegration: monitor.hookIntegration,
            agentReadTickEngine: monitor.readTickEngine,
            tokenWidgetRuntime: monitor.tokenWidgetRuntime,
            planes: monitor.registrations.map(\.plane),
            monitorIngress: monitor.ingress,
            monitorTransport: monitor.transport,
            sessionViewedOutlet: monitor.sessionViewedOutlet,
            islandUnreadTracker: islandUnreadTracker,
            sessionTokenUsageTracker: monitor.sessionTokenUsageTracker,
            agentQuotaCoordinator: monitor.quotaCoordinator,
            completionAdapter: monitor.completionAdapter,
            islandOverlay: islandOverlay
        )
        // Consent changes (settings switch / patrol auto-off) → that provider's data plane is turned on/off incrementally.
        monitor.hookIntegration.onConsentChanged = { [agentMonitoring] _ in
            Task { await agentMonitoring.applyConsent() }
        }
        // The hook health patrol hangs on the unified read layer's tick engine (60s tier): the healthy beat is a pure file read, and only drift goes through
        // self-heal; the engine starts and stops with runtime start/suspend, so patrol and monitoring lifecycle share one phase.
        monitor.readTickEngine.register(id: "hooks.health", interval: 60) { [agentMonitoring] in
            await agentMonitoring.runHookHealthPass()
        }
        return agentMonitoring
    }

    /// Island unread debug synthesizer (device stand-in): consumes the outlet's viewed signal + completion notification
    /// + snapshot, and the app layer manages unread itself; jump's local viewed is marked by the model callback markViewed.
    static func makeUnreadTracker(_ monitor: AgentMonitorComposition.Result) -> IslandUnreadTracker {
        IslandUnreadTracker(
            completionAdapter: monitor.completionAdapter,
            viewedOutlet: monitor.sessionViewedOutlet,
            makeSnapshotStream: { await monitor.coordinator.makeSnapshotStream() }
        )
    }

    private static func makeIslandModel(
        _ monitor: AgentMonitorComposition.Result, unread: IslandUnreadTracker
    ) -> AgentIslandModel {
        // The Island peek asks every registered agent, and the probe of one that is not running does nothing
        // (`AgentMonitoringRuntime.probeLivenessNow` asks the running planes and counts those).
        let livenessEvidenceOwners = monitor.registrations.map(\.plane.evidenceOwner)
        return AgentIslandModel(
            coordinator: monitor.coordinator,
            defaults: AppPreferenceStore.current,
            quota: monitor.quotaCoordinator,
            unread: unread,
            onPeekOpen: {
                // Island peek path for the immediate probe (isomorphic to app activation; the log carries the trigger source).
                SlashVibeLog.log(
                    "liveness.probe immediate source=islandPeekOpen registered=\(livenessEvidenceOwners.count)",
                    category: .agent,
                    level: .debug
                )
                for owner in livenessEvidenceOwners {
                    await owner.probeOnce()
                }
            }
        )
    }
}
