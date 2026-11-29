/// The response capability SlashVibe has for a user input request.
///
/// This describes capability only and does not store a socket, connection or source observation;
/// Infrastructure uses the UserInputID to look up the actual response channel.
public enum UserInputResponseCapability: Sendable, Equatable, Codable {
    /// The user can submit a response directly in SlashVibe and write it back to the agent.
    case writeBack

    /// SlashVibe can submit only cancel-type responses (decline / cancel);
    /// the main action must be completed back where the agent is (userAction only).
    case dismissOnly

    /// SlashVibe can only display the request; the user must go back to where the agent is to handle it.
    case sourceOnly
}
