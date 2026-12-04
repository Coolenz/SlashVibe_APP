/// Descriptive context of an agent session.
///
/// SessionDescriptor answers only "which session is this, what is it doing, and where is its working context".
/// Lifecycle state, activity time, user input and jump information are handled by other Presence types.
public struct SessionDescriptor: Sendable, Equatable {
    public let id: SessionID

    /// A title provided by the product or summarized from the session content; nil when not yet available.
    public var title: String?

    /// The working directory currently associated with the session; nil when the product does not provide one.
    public var workingDirectory: String?

    public init(
        id: SessionID,
        title: String? = nil,
        workingDirectory: String? = nil
    ) {
        self.id = id
        self.title = title
        self.workingDirectory = workingDirectory
    }
}
