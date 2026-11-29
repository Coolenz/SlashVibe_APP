import Foundation
import ServiceManagement

/// Launch at login: this App's system login item (`SMAppService.mainApp`).
/// State follows the system and no separate preference is stored; the user may also change it under "System Settings › General › Login Items".
public final class LoginItemController: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case enabled
        /// Registered, waiting for the user to approve it in System Settings.
        case requiresApproval
        case disabled
    }

    public init() {}

    public var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .disabled
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    public func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
