import Foundation
import SlashVibeDomain

/// One agent's token-usage source: the manifest streams that announce its sessions, the tail pool that
/// follows their files, and a line parser that reduces one line to a usage signal.
///
/// `SessionTokenUsageTracker` is provider-agnostic: it subscribes to every provider, normalizes
/// incremental and cumulative signals, and keys stored rows by `id`. A new agent adds a value here
/// instead of a case in the tracker.
public struct UsageProvider: Sendable {
    public let id: String
    public let manifests: [any SessionManifestSource]
    public let tailPool: any FileTailSource
    /// Parses one line; nil when the line carries neither usage nor a prompt signal.
    public let lineSignal: @Sendable (String) -> UsageSignal?

    public init(
        id: String,
        manifests: [any SessionManifestSource],
        tailPool: any FileTailSource,
        lineSignal: @escaping @Sendable (String) -> UsageSignal?
    ) {
        self.id = id
        self.manifests = manifests
        self.tailPool = tailPool
        self.lineSignal = lineSignal
    }
}

/// What one line contributes: usage in one of two shapes, plus whether the user sent a prompt.
public struct UsageSignal: Sendable, Equatable {
    public enum Usage: Sendable, Equatable {
        /// Usage attributed to this line; the tracker adds it directly.
        case increment(inputTokens: Int, outputTokens: Int, totalTokens: Int)
        /// A running total; the tracker diffs it against the session's previous value.
        case cumulative(inputTokens: Int, outputTokens: Int, totalTokens: Int)
    }

    public let usage: Usage?
    public let isHumanPrompt: Bool

    public init(usage: Usage?, isHumanPrompt: Bool) {
        self.usage = usage
        self.isHumanPrompt = isHumanPrompt
    }
}
