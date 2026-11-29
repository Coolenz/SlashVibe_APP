import Foundation

/// The response intent when the hook relay transports a hook event frame, determined by the `HookTransport` / relay configuration.
///
/// `blocking` means the frame expects a writeback response (e.g. approve/deny for PermissionRequest);
/// `fireAndForget` means the source only notifies and does not wait for a response. The provider adapter, together with each product's
/// source policy, uses this to decide `UserInputResponseCapability`.
public enum DeliveryMode: String, Sendable, Equatable, Codable {
    case fireAndForget
    case blocking
}
