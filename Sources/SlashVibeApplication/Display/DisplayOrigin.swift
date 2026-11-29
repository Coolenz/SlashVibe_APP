import Foundation

/// Which source is shown in the Screen slot.
public enum DisplayOrigin: Equatable, Sendable {
    /// The device's own dashboard page (rendered by firmware).
    case builtin
    /// The plugin draws itself.
    case plugin(String)
    /// The plugin has no on-screen display; the host shows its name.
    case nameCard(String)

    public var pluginID: String? {
        switch self {
        case .builtin: nil
        case .plugin(let id), .nameCard(let id): id
        }
    }
}
