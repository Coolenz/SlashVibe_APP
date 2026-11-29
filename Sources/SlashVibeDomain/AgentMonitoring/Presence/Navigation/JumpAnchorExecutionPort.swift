/// Outbound port used by Application when executing a user-initiated navigation intent.
///
/// Infrastructure owns all platform execution details. When the exact target is invalid, it must not silently fall back to merely opening the app.
public protocol JumpAnchorExecutionPort: Sendable {
    func open(
        _ anchor: JumpAnchor
    ) async throws(JumpAnchorExecutionError)
}
