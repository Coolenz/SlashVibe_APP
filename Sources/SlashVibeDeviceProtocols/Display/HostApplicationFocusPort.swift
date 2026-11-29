import Foundation
import SlashVibeDomain

public enum HostApplicationFocusError: Error, Sendable, Equatable {
    case applicationUnavailable
    case activationFailed
}

@MainActor
public protocol HostApplicationFocusPort: AnyObject, Sendable {
    /// Capture the actual foreground app, including the handoff destination.
    func captureExternalProcessIdentifier(beforeOpening anchor: JumpAnchor) throws(HostApplicationFocusError) -> pid_t
    func activate(processIdentifier: pid_t) throws(HostApplicationFocusError)
}
