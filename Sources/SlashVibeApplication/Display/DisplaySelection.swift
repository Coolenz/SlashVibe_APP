import Foundation

/// The display source selected by the user. `.automatic` until the user has pressed KEY4: whoever requests first gets the screen,
/// keeping the existing first-come-first-served behavior among plugins.
public enum DisplaySelection: Equatable, Sendable {
    case automatic
    case builtin
    case plugin(String)

    public var pluginID: String? {
        if case .plugin(let id) = self { return id }
        return nil
    }
}
