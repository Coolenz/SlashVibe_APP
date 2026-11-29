/// A JumpAnchor execution failure that Application can explain to the user.
///
/// The raw platform error is logged by Infrastructure itself and does not enter this type.
public enum JumpAnchorExecutionError: Error, Sendable, Equatable {
    /// The target terminal or app is unavailable.
    case hostUnavailable

    /// The app exists, but the exact session, tab, pane or workspace is no longer valid.
    case targetNotFound

    /// The target is still reasonable, but the platform call failed.
    case executionFailed
}
