import Foundation

/// Organization form of the provider config file.
public enum HookProviderConfigFormat: Sendable, Equatable {
    /// Claude / Codex hooks.json: `{hooks: {event: [{matcher, hooks:[{type,command,timeout}]}]}}`, grouped.
    case grouped
    /// OpenCode: does not change the provider config, writes a full set of plugin files into the plugin directory (`ProviderSpec.pluginFiles`).
    case pluginFiles
}
