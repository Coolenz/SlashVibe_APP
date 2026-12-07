import Foundation

/// A tracked session and its most recent real activity: what the over-age eviction decides on
/// (design/read-layer.md "Unified admission and lifecycle").
public struct TrackedActivity: Sendable, Equatable {
    public let sessionID: SessionID

    /// The latest real turn activity. nil while the value is unknown; an unknown value never stops reading.
    public let lastActivityAt: Date?

    public init(sessionID: SessionID, lastActivityAt: Date?) {
        self.sessionID = sessionID
        self.lastActivityAt = lastActivityAt
    }
}
