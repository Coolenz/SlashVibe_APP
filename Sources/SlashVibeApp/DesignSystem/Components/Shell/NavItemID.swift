import SwiftUI

enum NavItemID: String, CaseIterable, Identifiable {
    case home
    case dictionary
    case records
    /// A plugin's sidebar page (contribution point `contributes.sidebar`); which plugin it is is stored separately by the shell.
    case plugin
    /// Plugin management: install/uninstall, enable/disable, configuration and logs of installed plugins (main's plugin page).
    case plugins

    var id: String { rawValue }

    func title() -> String {
        switch self {
        case .home: return L10n.AppMain.hostNavHome
        case .dictionary: return L10n.AppMain.hostNavDictionary
        case .records: return L10n.AppMain.hostNavRecords
        case .plugin: return AppCopy.pluginsGroup
        case .plugins: return AppCopy.managePlugins
        }
    }
}
