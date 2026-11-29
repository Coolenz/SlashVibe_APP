import SlashVibeDomain

/// Read-only boundary from Agent Monitoring truth into embedded projection.
public protocol AgentMonitorSnapshotSource: Sendable {
    func makeSnapshotStream() async -> AsyncStream<AgentMonitorSnapshot>
}


extension AgentMonitorCoordinator: AgentMonitorSnapshotSource {}
