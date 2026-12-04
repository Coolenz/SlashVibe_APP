/// The minimum content the user needs to decide "whether to go handle it elsewhere".
///
/// The main action is completed outside SlashVibe (filling in a form in the main window, verification in the original app); only the
/// description needed for the reminder is stored here; the generic title is provided by Presentation.
public struct UserActionPrompt: Sendable, Equatable, Codable {
    /// Where the main action goes, which determines the jump method the island card offers.
    public enum Destination: Sendable, Equatable, Codable {
        /// Jump back to the agent's main window (MCP form / openai-form family).
        case mainWindow

        /// Go to the original app to complete verification (codex-contracts.md "Monitoring point catalog", the identity verification row).
        case nativeApp
    }

    /// The main body of the description given by the Agent: form = message; userVerification = title.
    public let message: String

    /// Supplementary description (userVerification = description; form = field-name summary); nil when the source does not provide one.
    public let detail: String?

    public let destination: Destination

    public init(
        message: String,
        detail: String? = nil,
        destination: Destination
    ) {
        precondition(!message.isEmpty, "message must not be empty")
        precondition(detail?.isEmpty != true, "detail must be nil or non-empty")
        self.message = message
        self.detail = detail
        self.destination = destination
    }
}
