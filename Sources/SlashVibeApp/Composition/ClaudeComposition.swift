import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// Claude's registration (design/agents/claude.md): the transcript and registry read layer, its evidence, quota side channel and
/// token usage, as one plane of the monitoring runtime.
@MainActor
enum ClaudeComposition {

    /// What stands between Claude's registration and the machine: where Claude Code and its desktop app keep their state, and what
    /// the registration asks the OS about their processes. The product's are the defaults; an integration scenario passes a sandbox's.
    struct Inputs {
        /// The roots of the desktop app's GUI session store. `AgentMonitorComposition.make` builds the store owners from them.
        var guiSessionStoreDirectories: [URL] = AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs()
        var projectsDirectory: URL = AgentMonitorPaths.claudeProjectsDirectoryURL()
        var sessionsDirectory: URL = AgentMonitorPaths.claudeSessionsRegistryDirectoryURL()
        /// `pgrep` and its answer: which `claude` processes are live.
        var processDetector = ClaudeProcessDetector()
        /// Whether Claude's desktop app runs.
        var appRunning: any AgentAppRunStateSource = AgentAppRunningDetector(
            bundleIdentifier: AgentAppRunningDetector.claudeDesktopBundleIdentifier)
        /// When a process started: the probe binds a session to the process that holds it by pid and launch time.
        var processStartTime: @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) }
        /// The statusLine usage integration: its socket and its cache, and where the desktop app keeps its usage.
        var statusLineSocket: URL = AgentMonitorPaths.claudeStatusLineSocketURL()
        var quotaCacheFile: URL = AgentMonitorPaths.stateDirectory().appendingPathComponent("claude-quota-cache.json")
        var desktopUsageDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude")
    }

    static func makeRegistration(_ context: AgentRegistrationContext) -> AgentRegistration {
        // Reachability is judged by session form: the live-session registry Claude Code maintains itself
        // (~/.claude/sessions/<pid>.json) + pgrep cross-check (SIGKILL orphan entries are not trusted)
        // + GUI Code list members (desktop app running ∧ not archived; ~/.claude is isomorphic to
        // Claude-3p/claude-code-sessions.
        // `ClaudeReachabilityDetector` owns the facts of a round (design/mechanisms.md "Process probes"): the process probes every
        // consumer reads, the registry entries and the GUI store entries; the registry owner runs the same `pgrep` once per
        // reconciliation on its own, because a registry file event usually means a process that has just started.
        // Claude-side reads are owner-ized — GUI store source + registry source (FSEvents + TTL), tail
        // pool, unified tick engine; ingress consumes only the manifest stream and the line-increment stream, with no polling
        // loop or directory enumeration of its own.
        let inputs = context.claude
        let guiStores = context.claudeGuiSessionStores
        let guiOwners = guiStores.map(\.owner)
        let fileTailPool = FileTailPool()
        let processDetector = inputs.processDetector
        let registrySource = ClaudeSessionRegistryOwner(
            directoryURL: inputs.sessionsDirectory,
            projectsRootURL: inputs.projectsDirectory,
            livePIDs: { [detector = processDetector] in detector.livePIDs() }
        )
        let reachability = ClaudeReachabilityDetector(
            processDetector: processDetector,
            appRunning: inputs.appRunning,
            registrySnapshot: { [registrySource] in await registrySource.rawSnapshot() },
            guiSnapshot: { [guiOwners] in await ClaudeGUISessionStoreOwner.union(of: guiOwners) },
            processStartTime: inputs.processStartTime
        )
        // Anchor reverse-derivation: tty / host resolution is process probing and stays in the resolver; every other fact comes from the probe.
        let anchorResolver = ClaudeTerminalAnchorResolver(reachability: reachability)
        let ingress = ClaudeTranscriptIngress(
            guiManifests: guiOwners,
            registryManifest: registrySource,
            tailPool: fileTailPool,
            reachability: reachability,
            anchorResolver: { [anchorResolver] sessionID in await anchorResolver.anchor(for: sessionID) }
        )
        // Engine registration (done when Composition assembles an owner; the engine knows no business logic): the 3s group is the tail,
        // the 10s group the GUI store / registry TTL.
        var reads = [AgentResidentRead(id: "claude.tail", interval: 3) { fileTailPool.tick() }]
        reads += guiStores.map { store in
            AgentResidentRead(id: "claude.gui-store[\(store.name)].ttl", interval: 10) {
                await store.owner.reconcile()
            }
        }
        reads.append(AgentResidentRead(id: "claude.registry.ttl", interval: 10) {
            await registrySource.reconcile()
        })

        // Division of labor: the probe supplies the per-session channel results (registry holding / GUI list membership); channel
        // merging (alive / absent / frozen) happens at the evidence source's outlet `ProbeMerge`; lifecycle bookkeeping and zombie-turn
        // death judgment are in the shared `SessionLivenessScanner` + `LivenessReducer`.
        // The evidence stream is driven by the engine's `claude.liveness` 3s beat calling `probeOnce()` to produce batches (the immediate
        // probe uses the same entry); the scanner only subscribes to the mapping.
        let evidence = MergingEvidenceSource(
            targets: { [ingress] in await LivenessProbeTarget.tracked(by: ingress) },
            probe: reachability,
            logLabel: "claude.liveness"
        )
        let scanner = SessionLivenessScanner(
            evidence: evidence.evidence,
            emit: { [coordinator = context.coordinator] updates in
                await coordinator.ingest(updates)
            }
        )
        reads.append(AgentResidentRead(id: "claude.liveness", interval: 3) { await evidence.probeOnce() })
        reads.append(AgentResidentRead(id: "claude.transcript.stale-evict", interval: 10) {
            await ingress.evictStaleSessions(now: Date())
        })

        // Claude Code actively pushes statusLine usage; the standalone IPC listener does not enter session hook reduction.
        let quotaSource = ClaudeStatusLineQuotaSource(
            transport: HookTransport(sockets: [.claudeCode: inputs.statusLineSocket]),
            cache: ClaudeQuotaCache(fileURL: inputs.quotaCacheFile),
            desktopUsage: ClaudeDesktopUsageCacheReader(desktopDirectory: inputs.desktopUsageDirectory),
        )

        // Token usage derivation consumer (design/read-layer.md "Unified read layer"): the agent supplies its manifest
        // streams, tail pool and line-signal reader; the tracker counts only new lines and writes through the stats store.
        let usageProvider = UsageProvider(
            id: "claude",
            manifests: guiOwners.map { $0 as any SessionManifestSource } + [registrySource],
            tailPool: fileTailPool,
            lineSignal: { line in
                ClaudeTranscriptTokenReader.signal(fromLine: line).map { signal in
                    UsageSignal(
                        usage: signal.assistantUsage.map {
                            UsageSignal.Usage.increment(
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
            provider: HookIntegrationStore.Provider.claudeCode.rawValue,
            product: .claudeCode,
            persistedIngress: ingress,
            manifestSources: guiOwners.map { $0 as any SessionManifestSourceOwner }
                + [registrySource as any SessionManifestSourceOwner],
            viewedSources: guiOwners,
            evidenceOwner: evidence,
            scanner: scanner,
            attachConsumers: { [coordinator = context.coordinator, ingress] in
                await coordinator.attach(ingress)
            },
            activateExtras: { [quotaSource] in
                await quotaSource.activate()
            },
            deactivateExtras: { [quotaSource] in
                await quotaSource.deactivate()
            },
            shutdownExtras: { [quotaSource] in
                await quotaSource.shutdown()
            }
        )
        return AgentRegistration(
            product: .claudeCode,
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
