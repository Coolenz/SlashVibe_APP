import Foundation

/// AX landmark ancestor description (platform-independent value type). Infrastructure normalizes it from the AX node's subrole:
/// `AXLandmarkMain` → `.main`, `AXLandmarkNavigation` → `.navigation`, etc.
/// `label` is the description of the landmark node (such as "Projects"/"Tasks"), and may be empty.
/// Domain uses `kind` to decide whether a candidate belongs to the sidebar (navigation/complementary) or the body (main).
public struct AIContentLandmark: Sendable, Equatable {
    public let kind: Kind
    public let label: String?

    public init(kind: Kind, label: String?) {
        self.kind = kind
        self.label = label
    }

    /// Landmark kind. Normalized from the AX subrole; unrecognized `AXLandmark*` fall into `.other`.
    public enum Kind: String, Sendable, Equatable {
        case main
        case navigation
        case complementary
        case region
        case search
        case other
    }
}
