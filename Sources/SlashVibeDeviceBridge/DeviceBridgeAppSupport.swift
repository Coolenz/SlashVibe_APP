import Foundation

/// The bridge is a standalone command-line target that does not link SlashVibeInfrastructure, so it mirrors here the layout of
/// `AppBundleIdentity.supportDirectoryName` and `AppSupportPaths.runtimeDirectory`.
/// The two values are checked by `AppSupportPathsTests` reading this file's source.
enum DeviceBridgeAppSupport {
    static let supportDirectoryName = "SlashVibe"

    /// Default path of the control socket in the app runtime directory; the user can override it with `--socket-path`.
    static func runtimeSocketPath(_ fileName: String) -> String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(supportDirectoryName, isDirectory: true)
            .appendingPathComponent("Runtime", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
            .path
    }
}
