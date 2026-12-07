import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// OpenCode's registration (design/agents/opencode.md): the session index read layer and its evidence as one plane of the monitoring
/// runtime. OpenCode has no quota source, no viewed signal and no token usage.
@MainActor
enum OpenCodeComposition {

    static func makeRegistration(_ context: AgentRegistrationContext) -> AgentRegistration {
        // OpenCode persistent ingress and evidence (onboarding profile "Resource table"): discovery recognizes only TUI holders,
        // evidence is synthesized from the background service process + TUI holder records.
        let index = OpenCodeSessionIndexOwner()
        let reachability = OpenCodeReachabilityDetector(viewers: context.openCodeViewerRegistry)
        let ingress = OpenCodeSessionIngress(index: index, reachability: reachability)
        var reads = [
            AgentResidentRead(id: "opencode.sessions.ttl", interval: 3) { await index.reconcile() },
            AgentResidentRead(id: "opencode.viewers", interval: 3) { await ingress.refresh() },
        ]

        let evidence = MergingEvidenceSource(
            targets: { [ingress] in await LivenessProbeTarget.tracked(by: ingress) },
            probe: reachability,
            logLabel: "opencode.liveness"
        )
        let scanner = SessionLivenessScanner(
            evidence: evidence.evidence,
            emit: { [coordinator = context.coordinator] updates in
                await coordinator.ingest(updates)
            }
        )
        reads.append(AgentResidentRead(id: "opencode.liveness", interval: 3) { await evidence.probeOnce() })
        reads.append(AgentResidentRead(id: "opencode.sessions.stale-evict", interval: 10) {
            await ingress.evictStaleSessions(now: Date())
        })

        let plane = ProviderDataPlane(
            provider: HookIntegrationStore.Provider.openCode.rawValue,
            product: .openCode,
            persistedIngress: ingress,
            manifestSources: [index],
            viewedSources: [],
            evidenceOwner: evidence,
            scanner: scanner,
            attachConsumers: { [coordinator = context.coordinator, ingress] in
                await coordinator.attach(ingress)
            },
            activateExtras: {},
            deactivateExtras: {},
            shutdownExtras: {}
        )
        return AgentRegistration(
            product: .openCode,
            plane: plane,
            residentReads: reads,
            agentProgramRunning: { [reachability] forceRefresh in
                await reachability.snapshot(forceRefresh: forceRefresh).agentProgramRunning
            },
            quotaSource: nil,
            usageProvider: nil
        )
    }
}
