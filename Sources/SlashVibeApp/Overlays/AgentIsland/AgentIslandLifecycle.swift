import Foundation

/// What the launch gate does to the Agent Island: it starts consuming snapshots when the gate opens and stops when the gate closes.
/// The monitoring runtime drives the Island through this protocol, so it can be assembled where the Island's windows must not open.
@MainActor
protocol AgentIslandLifecycle: AnyObject {
    func activate()
    func deactivate()
}
