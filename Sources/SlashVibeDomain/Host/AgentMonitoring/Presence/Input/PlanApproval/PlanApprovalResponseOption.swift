/// Writeback response option declared by the adapter (provider contract + SlashVibe extension).
///
/// Claude's native prompt has three options (of which "keep planning" comes with a feedback input box); SlashVibe splits it at the
/// catalog layer into four semantic options (auto / manual / revise / reject), with copy in its own style
/// rather than mirroring the provider verbatim (the native option 1/2 copy itself has several context variants).
public struct PlanApprovalResponseOption: Sendable, Equatable, Hashable, Codable {
    /// SlashVibe's internal response identifier, used as `PlanApprovalSubmission.responseOptionKey`.
    public let key: String

    /// The user-visible option title (SlashVibe copy).
    public let title: String

    /// Option description; nil when the source does not provide one.
    public let description: String?

    /// Whether this option carries free-text user feedback (true for revise-type options);
    /// when true, `PlanApprovalSubmission.feedback` is required.
    public let allowsFeedback: Bool

    public init(
        key: String,
        title: String,
        description: String? = nil,
        allowsFeedback: Bool = false
    ) {
        precondition(!key.isEmpty, "response option key must not be empty")
        precondition(!title.isEmpty, "response option title must not be empty")
        precondition(description?.isEmpty != true, "description must be nil or non-empty")
        self.key = key
        self.title = title
        self.description = description
        self.allowsFeedback = allowsFeedback
    }
}
