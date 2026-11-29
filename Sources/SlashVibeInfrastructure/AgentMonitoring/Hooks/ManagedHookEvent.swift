import Foundation

/// A single hook event that SlashVibe manages on some provider.
public struct ManagedHookEvent: Sendable, Equatable {
    public let eventName: String        // "PermissionRequest", "SessionStart", ...
    public let matcher: String?         // ".*" / "" / nil
    public let timeout: Int             // provider-side hook timeout (seconds)
    public let blocking: Bool           // decides the relay --blocking flag

    public init(eventName: String, matcher: String?, timeout: Int, blocking: Bool) {
        self.eventName = eventName
        self.matcher = matcher
        self.timeout = timeout
        self.blocking = blocking
    }
}
