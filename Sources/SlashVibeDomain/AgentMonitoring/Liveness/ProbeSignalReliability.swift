import Foundation

/// Probe signal reliability: the number of absent beats a channel declares as tolerable — hold window = (tolerated count + 1) × probe
/// cadence (for the formula and the semantics of the absorbed extra beat see `PresenceWindowPolicy`). Declared by the
/// channel that produces the evidence; the core reduction does not know providers — a new provider that forgets to declare it fails at compile time.
///
/// Orthogonal to the process identity kind (`AgentProcessKind`, whether a changed pid means rebind or ignore): the two are
/// declared by the channel separately and not derived from each other.
public enum ProbeSignalReliability: Sendable, Equatable, Hashable {
    /// System-authoritative signals (`NSRunningApplication` verdict, GUI list membership, kernel process table):
    /// absence is a fact, with no jitter to absorb.
    case authoritative
    /// An external child-process probe (`lsof` / `pgrep`) may jitter transiently; tolerate one more beat to absorb false absences.
    case bestEffort

    public var toleratedAbsences: Int {
        switch self {
        case .authoritative: return 1
        case .bestEffort: return 2
        }
    }
}
