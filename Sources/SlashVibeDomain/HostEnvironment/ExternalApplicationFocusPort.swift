import Foundation

/// Captures and restores the frontmost application around terminal jump —
/// including SlashVibe itself when the home window was focused.
/// Implemented by `FrontmostApplicationTracker` in SlashVibeInfrastructure so
/// Application coordinators can remember/restore focus without importing AppKit.
@MainActor
public protocol ExternalApplicationFocusPort: AnyObject, Sendable {
    /// Captures a process to restore after opening `anchor`. The platform
    /// implementation owns bundle-id knowledge and excludes the destination.
    func captureExternalProcessIdentifier(beforeOpening anchor: JumpAnchor) -> pid_t?
    func activate(processIdentifier: pid_t) -> Bool
}
