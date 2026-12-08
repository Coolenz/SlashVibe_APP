import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Behavior surface of the asset package install/uninstall adapter: package = isomorphic to install directory (exactly one root directory + valid manifest +
/// version), quarantine stripping, entry executable-bit normalization, same-id directory swap replacement, uninstall
/// clearing two places (install directory + hosted configuration). The zip uses the real `/usr/bin/ditto` to build and unpack packages.
@Suite
struct DevicePluginPackageInstallerTests {
    struct Layout {
        let root: URL
        var pluginsDirectory: URL { root.appendingPathComponent("plugins", isDirectory: true) }
        var configDirectory: URL { root.appendingPathComponent("plugin-configs", isDirectory: true) }
        var stagingRoot: URL { root.appendingPathComponent(".import-staging", isDirectory: true) }
    }

    private func makeLayout() throws -> Layout {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-installer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Layout(root: root)
    }

    private func makeInstaller(_ layout: Layout) -> DevicePluginPackageInstaller {
        DevicePluginPackageInstaller(
            pluginsDirectory: layout.pluginsDirectory,
            configDirectory: layout.configDirectory,
            stagingRoot: layout.stagingRoot)
    }

    /// Creates a plugin source directory and compresses it into a zip (keeping the root directory, i.e. the "compressed folder" form).
    /// quarantineEntry simulates the network-download attribute: set before packaging, and goes into the package with AppleDouble.
    private func makeArchive(
        folderName: String,
        manifestJSON: String,
        entryName: String = "run.sh",
        entryContents: String = "#!/bin/sh\nsleep 30\n",
        entryPermissions: Int? = 0o644,
        entrySymlinkTarget: String? = nil,
        quarantineEntry: Bool = false
    ) throws -> URL {
        let sourceRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-pkg-src-\(UUID().uuidString)", isDirectory: true)
        let folder = sourceRoot.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try manifestJSON.data(using: .utf8)!.write(to: folder.appendingPathComponent("manifest.json"))
        let entry = folder.appendingPathComponent(entryName)
        if let entrySymlinkTarget {
            try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: URL(fileURLWithPath: entrySymlinkTarget))
        } else {
            try entryContents.write(to: entry, atomically: true, encoding: .utf8)
            if let entryPermissions {
                try FileManager.default.setAttributes([.posixPermissions: entryPermissions], ofItemAtPath: entry.path)
            }
        }
        if quarantineEntry {
            setxattr(
                entry.path, "com.apple.quarantine", "0081;00000000;Safari;",
                25, 0, 0)
        }
        let archive = sourceRoot.appendingPathComponent("\(folderName).zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, archive.path]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else {
            throw DevicePluginInstallError.archiveUnreadable("fixture zip failed")
        }
        return archive
    }

    private func hasQuarantine(_ path: String) -> Bool {
        getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    @Test
    func inspectCommitRoundTripNormalizesEntryAndStripsQuarantine() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        let archive = try makeArchive(
            folderName: "alpha",
            manifestJSON: #"{"id":"a.alpha","displayName":"Alpha","entry":"run.sh","version":"1.2.3","author":"Ada","description":"Example"}"#,
            quarantineEntry: true)

        let draft = try await installer.inspect(archiveURL: archive)
        #expect(draft.manifest.id == "a.alpha")
        #expect(draft.manifest.version == "1.2.3")
        // Import-is-install contract: quarantine stripped and executable bit added (source package is 0644).
        let entry = draft.stagingDirectory.appendingPathComponent("run.sh")
        #expect(!hasQuarantine(entry.path))
        let permissions = try FileManager.default.attributesOfItem(atPath: entry.path)[.posixPermissions] as? Int
        #expect(permissions! & 0o111 != 0)

        let plugin = try await installer.commit(draft, replacing: nil)
        #expect(plugin.directory.lastPathComponent == "alpha")
        #expect(plugin.directory.path.hasPrefix(layout.pluginsDirectory.path))
        #expect(FileManager.default.fileExists(atPath: plugin.directory.appendingPathComponent("manifest.json").path))
        // After placement the staging area is cleared entirely.
        #expect(!FileManager.default.fileExists(atPath: layout.stagingRoot.path))
    }

    @Test
    func commitDisambiguatesFolderNameWhenTaken() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        // Placeholder: same directory name, different id (identity is by manifest id).
        try FileManager.default.createDirectory(
            at: layout.pluginsDirectory.appendingPathComponent("alpha", isDirectory: true),
            withIntermediateDirectories: true)
        let archive = try makeArchive(
            folderName: "alpha",
            manifestJSON: #"{"id":"other.id","displayName":"O","entry":"run.sh","version":"1.0.0"}"#)

        let draft = try await installer.inspect(archiveURL: archive)
        let plugin = try await installer.commit(draft, replacing: nil)

        #expect(plugin.directory.lastPathComponent == "alpha-2")
        #expect(FileManager.default.fileExists(atPath: plugin.directory.appendingPathComponent("manifest.json").path))
    }

    @Test
    func inspectRejectsStructurallyBadArchives() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)

        // Two top-level directories: not "exactly one root directory".
        let doubleRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-pkg-src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: doubleRoot.appendingPathComponent("one"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: doubleRoot.appendingPathComponent("two"), withIntermediateDirectories: true)
        let doubleArchive = doubleRoot.appendingPathComponent("double.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--sequesterRsrc", doubleRoot.path, doubleArchive.path]
        try zip.run()
        zip.waitUntilExit()

        await #expect(throws: DevicePluginInstallError.invalidStructure("archive must contain exactly one root folder")) {
            _ = try await installer.inspect(archiveURL: doubleArchive)
        }
        // After a structure failure the staging area leaves no residue.
        #expect(!FileManager.default.fileExists(atPath: layout.stagingRoot.path))

        // Non-zip content.
        let notZip = doubleRoot.appendingPathComponent("not.zip")
        try Data("definitely not a zip".utf8).write(to: notZip)
        await #expect(throws: DevicePluginInstallError.self) {
            _ = try await installer.inspect(archiveURL: notZip)
        }
    }

    @Test
    func inspectRejectsBadManifests() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)

        let broken = try makeArchive(
            folderName: "broken",
            manifestJSON: "{not json")
        await #expect(throws: DevicePluginInstallError.invalidManifest(.manifestUnreadable("manifest.json is not a JSON object"))) {
            _ = try await installer.inspect(archiveURL: broken)
        }

        // manifest missing version: rejected at manifest parsing, the same rule as the scan surface.
        let versionless = try makeArchive(
            folderName: "versionless",
            manifestJSON: #"{"id":"a.v","displayName":"V","entry":"run.sh"}"#)
        await #expect(throws: DevicePluginInstallError.invalidManifest(.missingField("version"))) {
            _ = try await installer.inspect(archiveURL: versionless)
        }
    }

    @Test
    func inspectRejectsEntrySymlinkEscapingPluginFolder() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        let archive = try makeArchive(
            folderName: "sneaky",
            manifestJSON: #"{"id":"a.sneaky","displayName":"S","entry":"pivot.sh","version":"1.0.0"}"#,
            entryName: "pivot.sh",
            entrySymlinkTarget: "/etc/hosts")

        await #expect(throws: DevicePluginInstallError.invalidStructure("entry must resolve inside the plugin folder")) {
            _ = try await installer.inspect(archiveURL: archive)
        }
    }

    @Test
    func inspectRejectsMissingEntry() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        // The manifest points to an entry that does not exist in the package: a defect of the package itself, rejected at the import gate,
        // and not left to be reported as an environment problem at startup.
        let archive = try makeArchive(
            folderName: "ghost",
            manifestJSON: #"{"id":"a.ghost","displayName":"G","entry":"nope.sh","version":"1.0.0"}"#)

        await #expect(throws: DevicePluginInstallError.invalidStructure("entry nope.sh not found in the package")) {
            _ = try await installer.inspect(archiveURL: archive)
        }
    }

    @Test
    func replaceSwapsDirectoryInPlaceKeepingFolderName() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        // Existing install: gamma directory, old marker file.
        let existing = layout.pluginsDirectory.appendingPathComponent("gamma", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try "old".write(to: existing.appendingPathComponent("old-marker.txt"), atomically: true, encoding: .utf8)
        // Upgrade package: same id, different root directory name.
        let archive = try makeArchive(
            folderName: "gamma-v2",
            manifestJSON: #"{"id":"a.gamma","displayName":"G","entry":"run.sh","version":"2.0.0"}"#)

        let draft = try await installer.inspect(archiveURL: archive)
        let plugin = try await installer.commit(draft, replacing: existing)

        // Replacement reuses the original directory name: an upgrade does not change the drop path.
        #expect(plugin.directory.lastPathComponent == "gamma")
        #expect(FileManager.default.fileExists(atPath: plugin.directory.appendingPathComponent("manifest.json").path))
        #expect(!FileManager.default.fileExists(atPath: plugin.directory.appendingPathComponent("old-marker.txt").path))
    }

    @Test
    func archiveThenInspectRoundTripsThePackageShape() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        let archive = try makeArchive(
            folderName: "shippable",
            manifestJSON: #"{"id":"a.ship","displayName":"S","entry":"run.sh","version":"3.1.0"}"#)
        let draft = try await installer.inspect(archiveURL: archive)
        let plugin = try await installer.commit(draft, replacing: nil)

        // The export side matches the import side: an exported zip imported again is still "exactly one root directory + valid manifest".
        let exportURL = layout.root.appendingPathComponent("shippable-export.zip")
        try await installer.archive(pluginDirectory: plugin.directory, to: exportURL)
        let reimported = try await installer.inspect(archiveURL: exportURL)
        #expect(reimported.manifest.id == "a.ship")
        #expect(reimported.manifest.version == "3.1.0")
    }

    @Test
    func uninstallRemovesDirectoryAndManagedConfig() async throws {
        let layout = try makeLayout()
        defer { try? FileManager.default.removeItem(at: layout.root) }
        let installer = makeInstaller(layout)
        let archive = try makeArchive(
            folderName: "bye",
            manifestJSON: #"{"id":"a.bye","displayName":"B","entry":"run.sh","version":"1.0.0"}"#)
        let draft = try await installer.inspect(archiveURL: archive)
        let plugin = try await installer.commit(draft, replacing: nil)
        let configFile = layout.configDirectory.appendingPathComponent("a.bye.json")
        try FileManager.default.createDirectory(at: layout.configDirectory, withIntermediateDirectories: true)
        try "{}".write(to: configFile, atomically: true, encoding: .utf8)

        try await installer.uninstall(directory: plugin.directory, pluginID: "a.bye")

        #expect(!FileManager.default.fileExists(atPath: plugin.directory.path))
        #expect(!FileManager.default.fileExists(atPath: configFile.path))
    }
}
