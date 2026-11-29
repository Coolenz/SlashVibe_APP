import Foundation
import SlashVibeDomain

public enum HostConversationScrollError: Error, Sendable, Equatable {
    case unsupportedHost
    case permissionMissing
    case targetUnavailable
    case targetChanged
    case eventCreationFailed
}

/// OS scrolling is isolated from the Application-owned gesture and motion state.
@MainActor
public protocol HostConversationScrollPort: AnyObject, Sendable {
    func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError)
    /// Positive values scroll toward newer content; negative values toward older content.
    func scroll(pixels: Int) throws(HostConversationScrollError)
    func clearTarget()
    /// Release cached calibration when the handoff/session ends.
    func resetTarget()
}

public extension HostConversationScrollPort {
    func resetTarget() { clearTarget() }
}
