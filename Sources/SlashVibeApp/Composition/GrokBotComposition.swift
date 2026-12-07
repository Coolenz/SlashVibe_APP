import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// Grok Bot's registration (design/agents/grok-bot.md): the local conversation cache as one plane of the monitoring runtime.
/// Grok Bot has no hooks and no manifest stream, so the plane is read-only and follows its own switch.
@MainActor
enum GrokBotComposition {

    /// The plane id. Grok Bot is outside the hook consent set, so it has no row in `HookIntegrationStore.Provider`.
    private static let provider = "grok"

    static func makeRegistration(_ context: AgentRegistrationContext) -> AgentRegistration {
        // The engine's 3s beat reads the local cache directly (no parsing if the fingerprint is unchanged).
        let appRunning = AgentAppRunningDetector(bundleIdentifier: GrokBotJumpLink.bundleIdentifier)
        let ingress = GrokBotIngress(
            reader: GrokBotCacheReader(
                root: GrokBotCacheReader.defaultRoot(home: FileManager.default.homeDirectoryForCurrentUser)),
            appRunning: appRunning
        )
        // The evidence covers every tracked bot, with or without a conversation cache; the desktop app running is the only channel.
        let evidence = MergingEvidenceSource(
            targets: { [ingress] in await ingress.livenessTargets() },
            probe: DesktopAppChannelProbe(appRunning: appRunning),
            logLabel: "grok.liveness"
        )
        let scanner = SessionLivenessScanner(
            evidence: evidence.evidence,
            emit: { [coordinator = context.coordinator] update in
                await coordinator.ingest(update)
            }
        )
        let reads = [
            AgentResidentRead(id: "grok.cache", interval: 3) { await ingress.tick() },
            AgentResidentRead(id: "grok.liveness", interval: 3) { await evidence.probeOnce() },
            AgentResidentRead(id: "grok.cache.stale-evict", interval: 10) {
                await ingress.evictStaleSessions(now: Date())
            },
        ]

        let plane = ProviderDataPlane(
            provider: Self.provider,
            product: .grokBot,
            persistedIngress: ingress,
            manifestSources: [],
            viewedSources: [],
            evidenceOwner: evidence,
            scanner: scanner,
            attachConsumers: { [coordinator = context.coordinator, ingress] in
                await coordinator.attach(ingress)
            },
            activateExtras: {},
            deactivateExtras: {},
            shutdownExtras: {},
            readOnlySwitch: { [hookIntegration = context.hookIntegration] in
                hookIntegration.grokBotEnabled
            }
        )
        return AgentRegistration(
            product: .grokBot,
            plane: plane,
            residentReads: reads,
            agentProgramRunning: { [appRunning] _ in await appRunning.isRunning() },
            quotaSource: nil,
            usageProvider: nil
        )
    }
}
