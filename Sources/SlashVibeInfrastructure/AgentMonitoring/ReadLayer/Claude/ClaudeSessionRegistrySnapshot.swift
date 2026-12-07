import Foundation

/// The entries of Claude Code's live-session registry at one read, and whether the registry could be read
/// (design/agents/claude.md "Perception").
///
/// The entries have not passed the holding judgment: it needs the live process set of the round, so the judgment stays with the
/// consumer. `available` is false before the first reconciliation, when the registry directory is missing and when every entry file
/// fails to parse; the entries are then empty.
public struct ClaudeSessionRegistrySnapshot: Sendable, Equatable {
    public let entries: [ClaudeSessionRegistryEntry]
    public let available: Bool

    public init(entries: [ClaudeSessionRegistryEntry], available: Bool) {
        self.entries = entries
        self.available = available
    }

    /// The snapshot of a registry that could not be read.
    public static let unavailable = ClaudeSessionRegistrySnapshot(entries: [], available: false)
}
