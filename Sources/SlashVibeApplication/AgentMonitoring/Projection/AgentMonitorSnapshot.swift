import Foundation
import SlashVibeDomain

/// A read-only snapshot that Agent Monitor publishes to the UI each time.
///
/// After each mutation (observation batch / route-unavailable / liveness /
/// dismiss / writeback) executes its effects, the Coordinator projects the current registry's display set into
/// one `AgentMonitorSnapshot` and emits it. The UI only reads this snapshot and does not hold the registry.
///
/// Scan domain = tool-reachable domain. The snapshot carries the derived display set (display = present ∧ fresh,
/// computed projection of `AgentPresenceIndex.shownPresences`) — display only advances with input and does not read the
/// wall clock; a session that leaves the window converges and disappears on the next tick.
public struct AgentMonitorSnapshot: Sendable, Equatable {
    public let presences: [SessionID: AgentPresence]

    public init(
        presences: [SessionID: AgentPresence] = [:]
    ) {
        self.presences = presences
    }
}
