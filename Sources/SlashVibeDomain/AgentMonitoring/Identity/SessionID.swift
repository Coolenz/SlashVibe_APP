/// SlashVibe's global identity for one agent session.
///
/// product acts as a namespace, because a product's native session ID is only guaranteed unique within its own scope.
/// productSessionID is an opaque value: Domain neither parses nor rewrites it, nor concatenates it with product into another kind of identity.
public struct SessionID: Hashable, Sendable, Codable {
    public let product: AgentProduct
    public let productSessionID: String

    public init(product: AgentProduct, productSessionID: String) {
        precondition(!productSessionID.isEmpty, "productSessionID must not be empty")
        self.product = product
        self.productSessionID = productSessionID
    }
}
