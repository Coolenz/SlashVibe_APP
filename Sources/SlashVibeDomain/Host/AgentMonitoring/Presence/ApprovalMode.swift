/// Cross-provider normalized tier of a session's approval policy (Claude Code / Codex).
///
/// Only answers "which tier is this session's approval intent", for consumption by behavior branches such as the island badge, notification noise reduction and CLI reminders;
/// it does not carry the provider's raw configuration (raw values go in `RawApprovalPolicy` for diagnostic display).
/// The UI consumes only this enum and does no combinational judgment on raw fields; combinations that cannot be mapped are always `unknown`,
/// preferring no mode label over a hard guess.
public enum ApprovalMode: Sendable, Hashable, Codable {
    /// Every action that needs confirmation asks a human (codex `untrusted`; claude `default`).
    case askAlways

    /// Fully automatic / YOLO: approvals are never asked (codex `never`; claude `bypassPermissions`).
    case autoAll

    /// The agent decides on its own: routine ones pass automatically, exceptions ask a human
    /// (codex `on-request` / `on-failure`; claude `acceptEdits`).
    case autoWithExceptions

    /// The policy cannot be read or mapped (claude `plan` and other non-approval semantics also fall into this tier).
    case unknown
}

/// The arbiter of escalation approvals (codex `approvals_reviewer`; in the GUI, "approve for me" and "request approval"
/// differ on the wire by just this one field). A first-class business field for the `on-request` session-hang axis verdict:
/// `autoReview` means escalation approvals are decided automatically by the Guardian, and a blocking hook card would hang it.
/// claude has no such concept; always `unknown`.
public enum ApprovalsReviewer: Sendable, Hashable, Codable {
    /// Human decides (codex `user`; GUI "request approval").
    case user

    /// The agent decides automatically (codex `auto_review`; GUI "approve for me").
    case autoReview

    /// Cannot be read, or an unknown value.
    case unknown
}

/// The provider's raw policy string before normalization, used only for diagnostic display.
public struct RawApprovalPolicy: Sendable, Hashable, Codable {
    /// Raw approval policy value: codex `approval_policy` (never / on-request / …);
    /// the `permission_mode` of the claude hook payload.
    public let approvalPolicy: String?

    /// Raw sandbox policy value (codex only): `sandbox_policy.type`
    /// (danger-full-access / workspace-write / …); always nil for claude.
    public let sandboxPolicy: String?

    public init(approvalPolicy: String?, sandboxPolicy: String? = nil) {
        self.approvalPolicy = approvalPolicy
        self.sandboxPolicy = sandboxPolicy
    }
}
