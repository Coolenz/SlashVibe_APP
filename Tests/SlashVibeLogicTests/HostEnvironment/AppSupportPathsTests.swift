import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite("AppSupportPaths")
struct AppSupportPathsTests {
    private let applicationSupport = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)

    @Test
    func appOwnedPathsKeepTheShippedLayout() {
        #expect(AppSupportPaths.root(in: applicationSupport).path
            == "/Users/someone/Library/Application Support/SlashVibe")
        #expect(AppSupportPaths.runtimeDirectory(in: applicationSupport).path
            == "/Users/someone/Library/Application Support/SlashVibe/Runtime")
        #expect(AppSupportPaths.firmwareUpdateDirectory(in: applicationSupport).path
            == "/Users/someone/Library/Application Support/SlashVibe/FirmwareUpdate")
        #expect(AppBundleIdentity.expectedBundleIdentifier == "com.slashvibe.desktop")
    }

    @Test
    func currentIdentityFeedsEveryAppOwnedPath() {
        let root = AppSupportPaths.root()
        #expect(root.lastPathComponent == AppBundleIdentity.supportDirectoryName)
        for path in [
            AppDatabasePaths.defaultStoreURL(), DictationRecordPaths.audioDirectoryURL(),
            UpdateStagingPaths.updatesDirectoryURL(),
            AgentMonitorPaths.baseDirectory(), AgentMonitorPaths.hookRelayURL(), FileKeymapStore.defaultURL(),
            AppSupportPaths.runtimeDirectory(), AppSupportPaths.firmwareUpdateDirectory(),
        ] {
            #expect(path.path.hasPrefix(root.path), "\(path.path) is outside \(root.path)")
        }
    }

    /// The device bridge and the device runtime helper are both standalone targets, and the control socket directory name relies on a source mirror;
    /// the value must match the app's, otherwise OTA / debug commands connect to the wrong app.
    @Test(arguments: [
        ("Sources/SlashVibeDeviceBridge/DeviceBridgeAppSupport.swift", "static let supportDirectoryName = \""),
        ("Sources/SlashVibeDeviceRuntime/main.swift", ".appendingPathComponent(\"SlashVibe\", isDirectory: true)"),
    ])
    func standaloneTargetsMirrorTheAppSupportDirectoryName(file: String, declarationMarker: String) throws {
        let source = try String(contentsOf: repositoryRoot.appendingPathComponent(file), encoding: .utf8)
        #expect(source.contains(declarationMarker))
        #expect(source.contains("\"Runtime\""))
        #expect(!source.contains("SlashVibe Next"))
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // HostEnvironment/
            .deletingLastPathComponent() // SlashVibeLogicTests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // repo root
    }
}
