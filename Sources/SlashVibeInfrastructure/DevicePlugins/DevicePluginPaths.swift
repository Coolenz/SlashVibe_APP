import Foundation

/// Disk layout of the plugin subsystem (ADR 0007): install directory `~/.slashvibe/plugins/<folder>/`,
/// configuration hosting area `~/.slashvibe/plugin-configs/<plugin-id>.json`, enablement state file
/// `~/.slashvibe/plugin-state.json`, with the whole subsystem converged under a single root, a dot directory in home --
/// the install directory is a management surface where users drop files manually; ~/Library is hidden by default in Finder and its path contains spaces,
/// so it is not suitable as a drop point for users; completely removing the plugin subsystem also only requires deleting this one root.
/// The install directory name is only an install unit and does not carry plugin identity -- identity is by the manifest id
/// (ADR 0007 decision 5); the configuration hosting area is separate from the user-droppable plugins/ -- host-written state
/// is not mixed into the plugin install directory (ADR 0007 decision 4), directory 0700, files 0600.
public enum DevicePluginPaths {
    public static func pluginsDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".slashvibe/plugins", isDirectory: true)
    }

    public static func configDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".slashvibe/plugin-configs", isDirectory: true)
    }

    public static func pluginStateFileURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".slashvibe/plugin-state.json", isDirectory: false)
    }

    /// Plugin private data directory `~/.slashvibe/plugin-data/<plugin-id>/` (0700), handed to the plugin at launch through
    /// `SLASHVIBE_PLUGIN_DATA`; its content is managed by the plugin. Uninstall only deletes the install directory and hosted configuration;
    /// this directory is kept, so the data is still there after reinstall.
    public static func dataDirectoryURL(pluginID: String, fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".slashvibe/plugin-data", isDirectory: true)
            .appendingPathComponent(pluginID, isDirectory: true)
    }

    /// Unpacking staging area for asset package import (dot directory, not in the scan surface); subdirectories left across runs are invalidated
    /// and cleared entirely at the next import.
    public static func importStagingRootURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".slashvibe/.import-staging", isDirectory: true)
    }
}
