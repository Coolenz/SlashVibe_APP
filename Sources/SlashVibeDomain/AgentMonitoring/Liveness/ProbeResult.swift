import Foundation

/// Output of one beat of a single probe channel: the three values each answer one thing — `held` I looked and it is held;
/// `absent` I looked and it is not; `silent` this beat did not cover it.
///
/// A hold carries the process identity (pid + launchTime + identity kind; a pid alone is meaningless — the process-identity
/// iron rule) and the reliability declared by this channel. Reliability (how many consecutive absences count) and identity kind (whether a changed pid
/// means rebind or ignore) are two orthogonal declarations: a kernel-introspection channel can be authoritative and rebind on a changed pid,
/// while a channel that probes via an external child process can jitter and a changed pid does not override the binding.
/// For the vocabulary and merge rules see docs/modules/AgentMonitoring/design/mechanisms.md "Liveness evidence source protocol".
public enum ProbeResult: Sendable, Equatable {
    case held(AgentProcessIdentity, reliability: ProbeSignalReliability)
    case absent(ProbeSignalReliability)
    case silent
}
