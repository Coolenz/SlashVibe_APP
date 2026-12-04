import Foundation

/// Liveness verdict after probe merging: exactly one per session per beat; disagreement among multiple channels is settled at the evidence source's exit,
/// and downstream (scanner / reducer) never faces multi-source disagreement.
///
/// For the rules see docs/modules/AgentMonitoring/design/mechanisms.md "Liveness evidence source protocol".
public enum MergedLiveness: Sendable, Equatable {
    /// Any channel held. The bound identity and reliability both take the first held channel in channel order
    /// (the hold-window duration follows the bound signal).
    case alive(AgentProcessIdentity, reliability: ProbeSignalReliability)
    /// The channels fully cover and are all absent; reliability takes the most conservative (the one with the longest hold window).
    case absent(ProbeSignalReliability)
    /// Some channel did not cover this beat and none is held: neither present nor absent is declared.
    case frozen
}

/// Pure probe-merge function.
public enum ProbeMerge {

    /// Input = the results of channels that produced output for this session this beat; order = the channel order declared by the provider profile
    /// — the binding preference when both hold is expressed by the order (Claude registry hold first, Codex
    /// GUI first).
    public static func merge(_ results: [ProbeResult]) -> MergedLiveness {
        for result in results {
            if case let .held(identity, reliability) = result {
                return .alive(identity, reliability: reliability)
            }
        }

        if results.contains(.silent) {
            return .frozen
        }

        let absentReliabilities = results.compactMap { result -> ProbeSignalReliability? in
            guard case let .absent(reliability) = result else { return nil }
            return reliability
        }
        guard let mostConservative = absentReliabilities.max(by: { $0.toleratedAbsences < $1.toleratedAbsences }) else {
            return .frozen
        }
        return .absent(mostConservative)
    }
}
