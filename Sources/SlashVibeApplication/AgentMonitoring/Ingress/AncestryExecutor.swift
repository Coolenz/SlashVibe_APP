import Foundation
import SlashVibeDomain

/// Resolve the agent process that executed this turn (design/perception.md "A2.4 Zombie-turn check"):
/// the direct parent of the relay in the ancestor chain = the agent process that invoked this hook.
/// A chain shorter than two levels (the relay has no parent process record, e.g. the peer has exited) or a missing start time for that process → nil (no record, death judgment does not take effect on this frame's products).
enum AncestryExecutor {
    static func resolve(_ ancestry: ProcessAncestry) -> AncestorProcess? {
        guard ancestry.chain.count >= 2 else { return nil }
        let executor = ancestry.chain[1]
        guard executor.launchTime != nil else { return nil }
        return executor
    }
}
