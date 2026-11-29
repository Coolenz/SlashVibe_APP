/// Product policy for consuming Screen observations. Negotiating navigation
/// metadata never opts the user into routing transcripts to a conversation.
public enum VoiceRoutingPolicy: Sendable, Equatable {
    /// Keep the existing focused-input dictation flow, regardless of Screen page.
    case focusedInput
    /// Resolve the immutable page context captured at the key edge.
    /// Selected by default to preserve the current product behavior.
    case presentedDetail
}
