/// Stable identity of a turn within one agent session.
///
/// turnKey is an opaque value that Infrastructure normalizes from the product's native Turn ID. SessionID
/// already provides the product namespace, so Application only needs to combine the two, without parsing or rewriting turnKey.
public struct TurnID: Hashable, Sendable {
    public let sessionID: SessionID
    public let turnKey: String

    public init(
        sessionID: SessionID,
        turnKey: String
    ) {
        precondition(!turnKey.isEmpty, "turnKey must not be empty")
        self.sessionID = sessionID
        self.turnKey = turnKey
    }
}
