import Foundation

/// Hook lane approval yield policy: data the provider declares in Composition, consumed
/// generically by bridge ingress. Yield = do not register a route, do not build an approval card, and reply to the relay with empty stdout (no decision;
/// the agent decides on its own or pops up its own UI). For the rule text see design/reduction.md "Hook lane yielding".
public struct HookLanePolicy: Sendable, Equatable {
    /// The yield rule decided by session surface (`SessionSurface`, determined when rollout registers).
    public enum ApprovalYieldRule: Sendable, Equatable {
        /// Approvals of this surface always yield.
        case always
        /// Yield only when the session is in the auto-decided tier (`approvalsAutoDecided`).
        case autoDecidedOnly
        /// Do not yield: the hook card works as before.
        case never
    }

    /// Surfaces not listed are treated as `.never` (no yield by default).
    public let approvalYield: [SessionSurface: ApprovalYieldRule]

    public init(approvalYield: [SessionSurface: ApprovalYieldRule] = [:]) {
        self.approvalYield = approvalYield
    }

    public func yieldsApproval(surface: SessionSurface, autoDecided: Bool) -> Bool {
        switch approvalYield[surface] ?? .never {
        case .always: return true
        case .autoDecidedOnly: return autoDecided
        case .never: return false
        }
    }

    /// A policy of all `.never` can skip the yield filter for the whole frame (including snapshot reads and sweeps).
    public var canYieldApprovals: Bool {
        approvalYield.values.contains { $0 != .never }
    }
}
