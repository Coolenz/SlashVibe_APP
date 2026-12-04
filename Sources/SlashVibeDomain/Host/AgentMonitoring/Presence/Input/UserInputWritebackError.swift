/// A UserInput writeback failure that Application can explain to the user.
///
/// Provider-specific raw errors are logged by Infrastructure itself and do not enter this type.
public enum UserInputWritebackError: Error, Sendable, Equatable {
    /// The original response channel is no longer valid; the request is still pending but can no longer be submitted from SlashVibe.
    case routeUnavailable

    /// A connection or transport failure occurred during writeback.
    case transportFailed
}
