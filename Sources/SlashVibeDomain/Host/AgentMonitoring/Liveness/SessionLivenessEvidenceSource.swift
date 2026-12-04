import Foundation

/// Liveness evidence for one probe round of a single session (per-session bounded): the merged verdict.
///
/// Shape invariant: each piece of evidence describes only **one** session's own reachability fact — the global broadcast of "any process starts →
/// all sessions alive" (the root cause of zombie cards in the Claude pgrep era, design/perception.md "Revoking an end",
/// the revival rule) is structurally inexpressible. The evidence source only merges channels and does not judge lifecycle: validity refresh,
/// wrap-up, revival and zombie-turn death verdicts are all in the shared consumer layer (`LivenessReducer`).
public struct SessionLivenessEvidence: Sendable, Equatable {
    public let sessionID: SessionID

    /// The merged verdict for this session this beat (`ProbeMerge`). alive carries the bound identity and reliability;
    /// frozen = some channel did not cover this beat and none holds; the lifecycle layer accounts for it with freeze semantics.
    public let liveness: MergedLiveness

    public init(
        sessionID: SessionID,
        liveness: MergedLiveness
    ) {
        self.sessionID = sessionID
        self.liveness = liveness
    }
}

/// Boundary diagnostic semantics for the evidence source being unavailable (used by the Infrastructure adapter to log).
///
/// The stream does not throw: **the whole source being unavailable = no batch is produced this round** (neither
/// alive nor absent is sent, no admission, no eviction, wait for the next round), and the stream does not terminate because of it. The weakening of a single probe
/// channel does not go through here: when the Claude registry is unavailable it is "the CLI channel is silent, the GUI channel works as usual",
/// expressed by the evidence source when merging (affected sessions produce frozen), and is not the whole source being unavailable.
public enum LivenessEvidenceSourceError: Error, Sendable, Equatable {
    case sourceUnavailable(reason: String)
}

/// Liveness evidence source port: the provider only answers "what is this session's merged verdict this beat".
///
/// Push direction (design/read-layer.md section "Unified read layer"): the owner probes on the engine cadence and pushes
/// **one batch per round** of
/// per-session evidence onto the stream; immediate probing (App activation / Island open) is carried by the owner's
/// concrete-type method and does not enter the port. Lifecycle verdicts (validity, wrap-up, revival, zombie-turn death)
/// belong to the shared layer (`SessionLivenessScanner` + `LivenessReducer`), and provider-side differences
/// all converge into channel order and channel declarations. Production rules:
/// - the array within a batch is keyed by `sessionID`, and each entry carries only that session's own verdict;
/// - **channel weakening = that channel is `.silent`, and the merged output is `.frozen`** (the narrowing when the Claude registry is
///   unavailable is expressed this way); omitting a session within a batch = the session is not in this source's coverage domain,
///   not silence;
/// - no output for the whole round = source-unavailable narrowing (no batch this round, the stream does not terminate).
public protocol SessionLivenessEvidenceSource: Sendable {
    /// One batch of per-session evidence per probe round (entries within a batch share the same round's probe time, with
    /// `checkedAt` stamped uniformly by the consumer).
    var evidence: AsyncStream<[SessionLivenessEvidence]> { get }
}
