import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SlashVibeDeviceProtocols

/// Codex's registration (design/agents/codex.md): the rollout read layer, its evidence, the IPC lane, quota side channel and token
/// usage, as one plane of the monitoring runtime.
@MainActor
enum CodexComposition {

    static func makeRegistration(_ context: AgentRegistrationContext) -> AgentRegistration {
        // `CodexRolloutIngress` — persistent ingress (Codex.app rollout). Discovery consumes the
        // threads persisted index source manifest stream (FSEvents + TTL), and line reads consume the tail pool (engine
        // 3s). Neither rollout directory enumeration nor session_index index reads exist — the index writer
        // was removed by Codex 26.928, so the index is no longer available.
        let threadsIndexSource = CodexThreadsIndexOwner()
        let tailPool = FileTailPool()
        // Codex's probe (design/mechanisms.md "Process probes"): one `lsof` run and one desktop app lookup per round.
        let appRunning = AgentAppRunningDetector(bundleIdentifier: AgentAppRunningDetector.codexBundleIdentifier)
        let cliWindowDetector = CodexCLIWindowDetector()
        let reachability = CodexReachabilityDetector(detector: cliWindowDetector, appRunning: appRunning)
        let ingress = CodexRolloutIngress(
            threadsIndex: threadsIndexSource,
            tailPool: tailPool,
            appRunning: appRunning,
            cliWindowDetector: cliWindowDetector,
            reachability: reachability
        )
        var reads = [
            AgentResidentRead(id: "codex.tail", interval: 3) { tailPool.tick() },
            AgentResidentRead(id: "codex.threads.ttl", interval: 3) { await threadsIndexSource.reconcile() },
        ]

        // Division of labor: the probe supplies the per-session channel results (GUI running / CLI window holding); channel merging
        // (alive / absent / frozen) happens at the evidence source's outlet `ProbeMerge`; lifecycle bookkeeping and zombie-turn death
        // judgment are in the shared `SessionLivenessScanner` + `LivenessReducer`.
        // The evidence stream is driven by the engine's `codex.liveness` 3s beat calling `probeOnce()` to produce batches (the immediate
        // probe uses the same entry); the scanner only subscribes to the mapping.
        let evidence = MergingEvidenceSource(
            targets: { [ingress] in await LivenessProbeTarget.tracked(by: ingress) },
            probe: reachability,
            logLabel: "codex.liveness"
        )
        let scanner = SessionLivenessScanner(
            evidence: evidence.evidence,
            emit: { [coordinator = context.coordinator] updates in
                await coordinator.ingest(updates)
            }
        )

        // The Codex global-state source is a viewed-signal stream (not a manifest stream), and its TTL reconciliation is registered separately:
        // fallback diffing when FSEvents drops events; while the gate is disabled, views are replayed as late edges after recovery.
        let globalStateOwner = CodexGlobalStateOwner()
        reads.append(AgentResidentRead(id: "codex.global-state.ttl", interval: 10) {
            await globalStateOwner.reconcile()
        })
        reads.append(AgentResidentRead(id: "codex.liveness", interval: 3) { await evidence.probeOnce() })
        reads.append(AgentResidentRead(id: "codex.rollout.stale-evict", interval: 10) {
            await ingress.evictStaleSessions(now: Date())
        })

        // Codex IPC lane: rollout-side sourceOnly question → IPC snapshot handle → writeBack.
        let routeIngress = CodexIPCRouteIngress(
            port: context.codexIpcReplyClient, routeRuntime: context.routeRuntime
        )
        let approvalIngress = CodexIPCApprovalIngress(
            port: context.codexIpcReplyClient, routeRuntime: context.routeRuntime
        )
        // Codex IPC lane diagnostics stream (route registration / parse failure / connection reset):
        // per the silence policy convention it does not enter user-visible UI, only logs.
        Task { @MainActor [routeIngress] in
            let events = await routeIngress.events
            for await event in events {
                switch event {
                case .routeRegistered(let conversationID, let requestKey):
                    SlashVibeLog.log(
                        "codexIpc.routeRegistered conv=\(String(conversationID.prefix(8))) request=\(String(requestKey.prefix(20)))",
                        category: .agent,
                        level: .debug
                    )
                case .resolveFailed(let requestKey, let reason):
                    SlashVibeLog.log(
                        "codexIpc.resolveFailed request=\(String(requestKey.prefix(20))) reason=\(reason)",
                        category: .agent,
                        level: .warning
                    )
                case .connectionReset(let removedRouteCount):
                    SlashVibeLog.log(
                        "codexIpc.connectionReset removedRoutes=\(removedRouteCount)",
                        category: .agent,
                        level: .warning
                    )
                case .connectionResetIgnored:
                    SlashVibeLog.log(
                        "codexIpc.connectionResetIgnored reason=lane suspended",
                        category: .agent,
                        level: .info
                    )
                }
            }
        }

        // Agent quota: the Codex official app-server provides the account-window source of truth. The desktop IPCRouter
        // does not promise to forward that RPC, so it cannot serve as the first-screen balance source. Device display consumes only through the projection
        // adapter and does not depend on process or protocol details.
        let quotaSource = CodexAppServerQuotaSource(client: CodexAppServerQuotaClient())

        // Token usage derivation consumer (design/read-layer.md "Unified read layer"): the agent supplies its manifest
        // streams, tail pool and line-signal reader; the tracker counts only new lines and writes through the stats store.
        let usageProvider = UsageProvider(
            id: "codex",
            manifests: [threadsIndexSource],
            tailPool: tailPool,
            lineSignal: { line in
                CodexRolloutTokenReader.signal(fromLine: line).map { signal in
                    UsageSignal(
                        usage: signal.cumulativeUsage.map {
                            UsageSignal.Usage.cumulative(
                                inputTokens: $0.inputTokens,
                                outputTokens: $0.outputTokens,
                                totalTokens: $0.totalTokens
                            )
                        },
                        isHumanPrompt: signal.isHumanPrompt
                    )
                }
            }
        )

        let plane = ProviderDataPlane(
            provider: HookIntegrationStore.Provider.codex.rawValue,
            product: .codex,
            persistedIngress: ingress,
            manifestSources: [threadsIndexSource],
            viewedSources: [globalStateOwner],
            evidenceOwner: evidence,
            scanner: scanner,
            attachConsumers: { [coordinator = context.coordinator, ingress, routeIngress, approvalIngress] in
                await coordinator.attach(ingress)
                await routeIngress.attach(coordinator)
                await approvalIngress.attach(coordinator)
            },
            activateExtras: { [routeIngress, approvalIngress, quotaSource] in
                await routeIngress.activate()
                await approvalIngress.activate()
                quotaSource.activate()
            },
            deactivateExtras: { [routeIngress, approvalIngress, replyClient = context.codexIpcReplyClient, quotaSource] in
                await routeIngress.deactivate()
                await approvalIngress.deactivate()
                await quotaSource.deactivate()
                await replyClient.deactivate()
            },
            shutdownExtras: { [quotaSource, replyClient = context.codexIpcReplyClient, routeIngress, approvalIngress] in
                await quotaSource.shutdown()
                await replyClient.shutdown()
                await routeIngress.shutdown()
                await approvalIngress.shutdown()
            }
        )
        return AgentRegistration(
            product: .codex,
            plane: plane,
            residentReads: reads,
            agentProgramRunning: { [reachability] forceRefresh in
                await reachability.snapshot(forceRefresh: forceRefresh).agentProgramRunning
            },
            quotaSource: quotaSource,
            usageProvider: usageProvider
        )
    }
}
