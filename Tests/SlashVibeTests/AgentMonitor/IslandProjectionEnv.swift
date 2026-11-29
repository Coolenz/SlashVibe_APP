import Foundation
import SlashVibeDeviceProtocols
@testable import SlashVibeApp
import SlashVibeApplication
import SlashVibeDomain

/// Unified assembly for AgentIslandModel projection tests: coordinator (empty ports) + isolated defaults
/// (island preferences get deterministic initial values) + model factory. The model's dependency surface (quota / unread /
/// onPeekOpen) is wired only here -- evolution of composition root dependencies is absorbed at this single point.
@MainActor
final class IslandProjectionEnv {
    let coordinator = makeAgentMonitorCoordinatorForTest()
    let defaults: UserDefaults
    private let defaultsCleanup: () -> Void

    init() {
        let ephemeral = makeEphemeralDefaults("slv-island-projection")
        ephemeral.defaults.set(false, forKey: AppPreferenceKeys.AgentIsland.showTasks)
        defaults = ephemeral.defaults
        defaultsCleanup = ephemeral.cleanup
    }

    func makeModel(
        quota: AgentQuotaCoordinator? = nil,
        unread: IslandUnreadTracker? = nil,
        onPeekOpen: (@MainActor @Sendable () async -> Void)? = nil
    ) -> AgentIslandModel {
        AgentIslandModel(
            coordinator: coordinator,
            defaults: defaults,
            quota: quota,
            unread: unread,
            onPeekOpen: onPeekOpen
        )
    }

    func cleanup() {
        defaultsCleanup()
    }
}
