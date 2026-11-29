import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

/// The replacement sequence (backup → place → clear backup / rollback / unwritable fallback) does not depend on hdiutil or
/// codesign, and drives swapIntoPlace directly to verify on-disk behavior.
@Suite
struct AppPackageInstallerSwapTests {
    private func makeAppBundle(in directory: URL, name: String, marker: String) throws -> URL {
        let appURL = directory.appendingPathComponent(name, isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: contents.appendingPathComponent("marker"))
        return appURL
    }

    private func marker(of appURL: URL) throws -> String {
        let url = appURL.appendingPathComponent("Contents/marker")
        return String(data: try Data(contentsOf: url), encoding: .utf8) ?? ""
    }

    /// The manual directory is independent of the apps parent directory (so in the production layout too: the staging area is not under /Applications).
    private func makeContext() throws -> (apps: URL, manual: URL, installer: AppPackageInstaller) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-install-\(UUID().uuidString)", isDirectory: true)
        let apps = base.appendingPathComponent("apps", isDirectory: true)
        let manual = base.appendingPathComponent("manual-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        return (apps, manual, AppPackageInstaller(manualStagingDirectory: manual))
    }

    @Test
    func writableParentSwapsNewAppAndCleansBackup() async throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.apps.deletingLastPathComponent()) }
        let currentApp = try makeAppBundle(in: context.apps, name: "SlashVibe.app", marker: "old")
        // The source package and target parent directory are placed separately (production layout: the source is on a mounted volume, and copying does not consume the source).
        let sourceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        let newApp = try makeAppBundle(in: sourceRoot, name: "New.app", marker: "new")

        let outcome = try await context.installer.swapIntoPlace(
            newAppURL: newApp, currentAppURL: currentApp)

        #expect(outcome == .installed(appURL: currentApp))
        #expect(try marker(of: currentApp) == "new")
        #expect(try marker(of: newApp) == "new")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: context.apps.path)
        #expect(leftovers == ["SlashVibe.app"])
    }

    /// The source directory has no write permission (simulating an hdiutil -readonly mounted volume: rename/unlink of entries in the source
    /// is rejected): placement can only complete by copying the whole package, and moving from the source is not allowed.
    @Test
    func readOnlySourceDirectoryStillInstallsByCopy() async throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.apps.deletingLastPathComponent()) }
        let currentApp = try makeAppBundle(in: context.apps, name: "SlashVibe.app", marker: "old")
        let mountRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-mount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mountRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: mountRoot.path)
            try? FileManager.default.removeItem(at: mountRoot)
        }
        let newApp = try makeAppBundle(in: mountRoot, name: "SlashVibe.app", marker: "new")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: mountRoot.path)

        let outcome = try await context.installer.swapIntoPlace(
            newAppURL: newApp, currentAppURL: currentApp)

        #expect(outcome == .installed(appURL: currentApp))
        #expect(try marker(of: currentApp) == "new")
        #expect(try marker(of: newApp) == "new")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: context.apps.path)
        #expect(leftovers == ["SlashVibe.app"])
    }

    /// The new package disappears before placement (the mounted volume is ejected externally, etc.): the old package must be restored as it was.
    @Test
    func failedSwapRollsCurrentAppBack() async throws {
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.apps.deletingLastPathComponent()) }
        let currentApp = try makeAppBundle(in: context.apps, name: "SlashVibe.app", marker: "old")
        let vanishedNewApp = context.apps.appendingPathComponent("Vanished.app", isDirectory: true)

        var thrown: AppPackageInstallError?
        do {
            _ = try await context.installer.swapIntoPlace(
                newAppURL: vanishedNewApp, currentAppURL: currentApp)
        } catch let error as AppPackageInstallError {
            thrown = error
        }
        guard case .installFailed = thrown else {
            Issue.record("expected installFailed, got \(String(describing: thrown))")
            return
        }
        #expect(try marker(of: currentApp) == "old")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: context.apps.path)
        #expect(leftovers == ["SlashVibe.app"])
    }

    @Test
    func nonWritableParentFallsBackToManualDrag() async throws {
        let context = try makeContext()
        let currentApp = try makeAppBundle(in: context.apps, name: "SlashVibe.app", marker: "old")
        let newApp = try makeAppBundle(in: context.apps, name: "New.app", marker: "new")
        // Pre-place a stale manual drag directory: replace the whole directory, without mixing with old content.
        _ = try makeAppBundle(in: context.manual, name: "SlashVibe.app", marker: "stale")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: context.apps.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: context.apps.path)
            try? FileManager.default.removeItem(at: context.apps.deletingLastPathComponent())
        }

        let outcome = try await context.installer.swapIntoPlace(
            newAppURL: newApp, currentAppURL: currentApp)

        let guidanceURL = context.manual.appendingPathComponent("SlashVibe.app", isDirectory: true)
        #expect(outcome == .manualDragRequired(appURL: guidanceURL))
        #expect(try marker(of: guidanceURL) == "new")
        #expect(try marker(of: currentApp) == "old")
    }
}
