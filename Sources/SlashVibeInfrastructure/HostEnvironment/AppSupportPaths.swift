import Foundation

/// The single source of derivation for the App data directory: `~/Library/Application Support/SlashVibe/`.
/// All files that live under the App's own data directory (database, dictation audio, plugins, keymap, update staging, firmware activation records, runtime sockets and locks)
/// take their root from here, and no longer each assemble `"SlashVibe"` themselves.
public enum AppSupportPaths {
    /// The user domain `~/Library/Application Support`.
    public static func applicationSupportDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// The App's data directory.
    public static func root(fileManager: FileManager = .default) -> URL {
        root(in: applicationSupportDirectory(fileManager: fileManager))
    }

    public static func root(in applicationSupportDirectory: URL) -> URL {
        applicationSupportDirectory.appendingPathComponent(AppBundleIdentity.supportDirectoryName, isDirectory: true)
    }

    /// Runtime directory: single-instance lock and device control sockets (`screen-ota.sock`, `screen-debug.sock`).
    /// The device bridge derives the default socket with the same layout (`DeviceBridgeAppSupport`).
    public static func runtimeDirectory(fileManager: FileManager = .default) -> URL {
        runtimeDirectory(in: applicationSupportDirectory(fileManager: fileManager))
    }

    public static func runtimeDirectory(in applicationSupportDirectory: URL) -> URL {
        root(in: applicationSupportDirectory).appendingPathComponent("Runtime", isDirectory: true)
    }

    /// Firmware activation record directory (`screen-activation.json`, `mic-activation.json`).
    public static func firmwareUpdateDirectory(fileManager: FileManager = .default) -> URL {
        firmwareUpdateDirectory(in: applicationSupportDirectory(fileManager: fileManager))
    }

    public static func firmwareUpdateDirectory(in applicationSupportDirectory: URL) -> URL {
        root(in: applicationSupportDirectory).appendingPathComponent("FirmwareUpdate", isDirectory: true)
    }
}
