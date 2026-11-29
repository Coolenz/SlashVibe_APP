import AppKit
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

enum AppLaunchRole: Equatable {
    case production
    case testHost

    static func resolve(environment: [String: String]) -> AppLaunchRole {
        environment["SLASHVIBE_TEST_HOST"] == "1" ? .testHost : .production
    }

    var startsDeviceHardware: Bool { self == .production }
}

@MainActor
enum AppLaunchContext {
    private static var didPresentMislaunchAlert = false
    static let launchRole = AppLaunchRole.resolve(
        environment: ProcessInfo.processInfo.environment
    )

    static func presentMislaunchAlertIfNeeded() {
        guard launchRole == .production else { return }
        guard !AppBundleIdentity.isPackagedApp else { return }
        guard !didPresentMislaunchAlert else { return }
        didPresentMislaunchAlert = true

        SlashVibeLog.log(
            "mislaunch detected: \(AppBundleIdentity.launchDiagnostic)",
            category: .ui,
            level: .error
        )

        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Please launch from SlashVibe.app"
        alert.informativeText = """
        The current process is not SlashVibe.app, so the Accessibility permission cannot be matched and text cannot be pasted automatically after transcription.

        The authorization needed is for SlashVibe in the menu bar (bundle id: \(AppBundleIdentity.expectedBundleIdentifier)), not the bare SlashVibeApp executable. In the Accessibility list, turn off SlashVibeApp and keep only SlashVibe.

        For development, run:
        open .build/xcode-derived-data/Build/Products/Debug/SlashVibe.app
        or run ./Scripts/build/build_app.sh and then open dist/SlashVibe.app

        Current launch path:
        \(Bundle.main.bundlePath)
        """
        alert.addButton(withTitle: "Open the correct app")
        alert.addButton(withTitle: "Got it")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            openPackagedAppIfAvailable()
        }
    }

    private static func openPackagedAppIfAvailable() {
        let fileManager = FileManager.default
        var candidates: [String] = []
        let cwd = fileManager.currentDirectoryPath
        if !cwd.isEmpty {
            candidates.append(cwd + "/dist/SlashVibe.app")
            candidates.append(cwd + "/.build/xcode-derived-data/Build/Products/Debug/SlashVibe.app")
        }

        var url = URL(fileURLWithPath: Bundle.main.bundlePath)
        for _ in 0..<10 {
            let root = url.path
            candidates.append(root + "/dist/SlashVibe.app")
            candidates.append(root + "/.build/xcode-derived-data/Build/Products/Debug/SlashVibe.app")
            if fileManager.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
                break
            }
            url.deleteLastPathComponent()
        }

        for candidate in candidates {
            let resolved = URL(fileURLWithPath: candidate).standardized.path
            guard fileManager.fileExists(atPath: resolved) else { continue }
            NSWorkspace.shared.open(URL(fileURLWithPath: resolved))
            return
        }
    }
}
