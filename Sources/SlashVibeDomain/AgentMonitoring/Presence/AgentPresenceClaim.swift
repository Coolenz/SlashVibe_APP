import Foundation

/// Presence claim of a persisted-discovered session — the type carrier of the "discovered ⇒ actionable" contract.
///
/// First principles: the island shows the user only sessions the user can act on. Actionable = has a precise jump
/// anchor, or is held by a live process (perceivable but without a precise target, e.g. the VS Code integrated terminal). The provider
/// must first prove the anchor or live hold with its own discovery predicate, then explicitly construct the claim; a Domain type cannot
/// prove external process facts on Infrastructure's behalf.
///
/// First discovery of persisted sessions is delivered uniformly through `persistedObservations` as started / descriptor /
/// initial jumpAnchor / session surface; when an already-discovered `heldWithoutAnchor` later gains
/// a GUI target, it goes only through `persistedJumpAnchorObservation` for the missing → present upgrade. The hook
/// push path's SessionStart bundle is naturally paired and is not bound by this.
///
/// For the admission rules see providers.md pitfall E4 (docs/modules/AgentMonitoring/providers.md).
public struct AgentPresenceClaim: Equatable, Sendable {

    /// The actionability verdict at discovery time.
    public enum Operability: Equatable, Sendable {
        /// A precise jump target can be constructed (terminal anchor / GUI session deep link).
        case anchorable(JumpAnchor)
        /// Held by a live process but without a precise jump target: perceivable (visible in the terminal), cannot jump precisely.
        case heldWithoutAnchor
    }

    /// Ownership key.
    public let sessionID: SessionID
    /// Actionability at discovery time (the typed expression of "discovered ⇒ actionable").
    public let operability: Operability
    /// Description fields (`SessionDescriptorObservation` has its own "at least one field" precondition;
    /// when the caller has no fields, pass nil and wait for tail lines to fill them in).
    public let descriptor: SessionDescriptorObservation?
    /// Session surface (derived from the same branch decision as the discovery predicate: window held → `.cli`, not held and GUI
    /// running / directory card → `.gui`; `.unknown` when undetermined, producing no surface observation).
    public let surface: SessionSurface
    /// The time the session truly started (the timestamp of session meta; falls back to discovery time if missing).
    public let occurredAt: Date

    public init(
        sessionID: SessionID,
        operability: Operability,
        descriptor: SessionDescriptorObservation?,
        surface: SessionSurface = .unknown,
        occurredAt: Date
    ) {
        self.sessionID = sessionID
        self.operability = operability
        self.descriptor = descriptor
        self.surface = surface
        self.occurredAt = occurredAt
    }

    /// The canonical entry from first claim → persisted observation. The occurredAt convention matches the push path's
    /// SessionStart bundle: `started` / `descriptor` use the session's true start time,
    /// `jumpAnchor` / `surface` use the discovery time (both are declarations at the discovery moment, not valid forever;
    /// clearing out expired ones belongs to liveness). `heldWithoutAnchor` produces no anchor observation (an honest "none").
    /// `surface == .unknown` produces no surface observation (no information; Presence's initial state is already unknown).
    public func persistedObservations(observedAt: Date) -> [AgentObservation] {
        var observations = [
            AgentObservation(
                sessionID: sessionID,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: .persistedRecord,
                payload: .session(.started)
            )
        ]
        if let descriptor {
            observations.append(
                AgentObservation(
                    sessionID: sessionID,
                    occurredAt: occurredAt,
                    observedAt: observedAt,
                    evidence: .persistedRecord,
                    payload: .session(.descriptor(descriptor))
                )
            )
        }
        if case .anchorable(let anchor) = operability {
            observations.append(Self.persistedJumpAnchorObservation(
                sessionID: sessionID,
                anchor: anchor,
                observedAt: observedAt
            ))
        }
        if surface != .unknown {
            observations.append(
                AgentObservation(
                    sessionID: sessionID,
                    occurredAt: observedAt,
                    observedAt: observedAt,
                    evidence: .persistedRecord,
                    payload: .session(.surface(surface))
                )
            )
        }
        return observations
    }

    /// The unified construction entry for persisted anchors. First discovery calls it from `persistedObservations`;
    /// when a tracked `heldWithoutAnchor` session later enters the GUI list, it is likewise re-issued
    /// once as an application anchor through this entry only. The time of the anchor fact is the time that target was discovered.
    public static func persistedJumpAnchorObservation(
        sessionID: SessionID,
        anchor: JumpAnchor,
        observedAt: Date
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: observedAt,
            observedAt: observedAt,
            evidence: .persistedRecord,
            payload: .session(.jumpAnchor(anchor))
        )
    }
}
