/// Global identity of a subagent within one agent session.
///
/// A product-provided subagent ID is assumed unique only within its owning session;
/// Domain does not parse or rewrite this opaque value.
public struct SubagentID: Hashable, Sendable {
    public let sessionID: SessionID
    public let productSubagentID: String

    public init(
        sessionID: SessionID,
        productSubagentID: String
    ) {
        precondition(!productSubagentID.isEmpty, "productSubagentID must not be empty")
        self.sessionID = sessionID
        self.productSubagentID = productSubagentID
    }
}
