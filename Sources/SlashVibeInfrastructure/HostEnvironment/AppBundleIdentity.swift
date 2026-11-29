import Foundation

public enum AppBundleIdentity {
    public static let expectedBundleIdentifier = "com.slashvibe.desktop"
    public static let supportDirectoryName = "SlashVibe"

    public static var currentBundleIdentifier: String? {
        Bundle.main.bundleIdentifier
    }

    /// True only when running inside the signed `SlashVibe.app` bundle.
    public static var isPackagedApp: Bool {
        currentBundleIdentifier == expectedBundleIdentifier
    }

    public static var launchDiagnostic: String {
        "bundleID=\(currentBundleIdentifier ?? "nil") bundlePath=\(Bundle.main.bundlePath)"
    }
}
