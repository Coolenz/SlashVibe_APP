import Foundation

/// What the host may do with a plugin of one kind. The binding from `PluginKind` to these attributes is fixed: a manifest
/// declares only its kind, and every host mechanism reads the attribute instead of comparing kinds. A new kind therefore has to
/// answer each question here once, where the compiler rejects an incomplete `PluginKind.attributes`, and no mechanism is left
/// treating it as a device plugin (docs/modules/Plugins/plugin-package-v1.md "Plugin Kind (`kind`)").
public struct PluginKindAttributes: Sendable, Equatable {
    /// How the host runs the plugin's process.
    public enum Lifecycle: Sendable, Equatable {
        /// Launched with the app and held by process management until the plugin is disabled or the app stops.
        case longRunning
        /// No process between uses: the host launches the entry for each use and ends it afterwards.
        case oneShot
    }

    public let lifecycle: Lifecycle
    /// Whether the plugin can take over the device screen. An enabled plugin that can is a candidate of the KEY4 display-source
    /// cycle (ADR 0008 "Host-driven display switching") and has a screen preview on the plugin management page.
    public let showsOnDeviceScreen: Bool
    /// Whether the manifest may declare an in-App page. A page talks to the plugin process over PluginLink, which only a
    /// long-running process has.
    public let allowsPage: Bool

    init(lifecycle: Lifecycle, showsOnDeviceScreen: Bool, allowsPage: Bool) {
        self.lifecycle = lifecycle
        self.showsOnDeviceScreen = showsOnDeviceScreen
        self.allowsPage = allowsPage
    }
}
