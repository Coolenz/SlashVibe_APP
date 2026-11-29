import Darwin
import Foundation
import SlashVibeDomain

/// Asset package install/uninstall adapter. A package is isomorphic to an install directory: unzipping yields exactly one root directory containing a valid
/// manifest.json; a plugin folder can also be imported directly (copied into the staging area and then run through the same validation and placement); unpacking uses `/usr/bin/ditto` (keeps executable bits and correctly handles the AppleDouble metadata of Finder
/// archives). Import only validates the package itself -- engine resolution and version satisfaction are
/// startup-time diagnostics and are not gated here.
/// Placement contract: strip quarantine (a package downloaded from the network that is not stripped is killed by Gatekeeper; import is
/// an explicit install action by the user) and normalize the entry executable bit (zips made by Windows tools often lose `+x`).
/// Same-id replacement is implemented by swapping directories, with rollback to restore the original directory on failure; the hosted configuration file is not touched by replacement
/// (existing values converge according to the manifest upgrade).
public actor DevicePluginPackageInstaller: DevicePluginInstallerPort {
    private let fileManager: FileManager
    private let pluginsDirectory: URL
    private let configDirectory: URL
    private let stagingRoot: URL

    /// The directory parameters default to the `~/.slashvibe` subsystem layout (DevicePluginPaths); tests inject
    /// a temporary directory and do not touch the real home.
    public init(
        fileManager: FileManager = .default,
        pluginsDirectory: URL? = nil,
        configDirectory: URL? = nil,
        stagingRoot: URL? = nil
    ) {
        self.fileManager = fileManager
        self.pluginsDirectory = pluginsDirectory ?? DevicePluginPaths.pluginsDirectoryURL(fileManager: fileManager)
        self.configDirectory = configDirectory ?? DevicePluginPaths.configDirectoryURL(fileManager: fileManager)
        self.stagingRoot = stagingRoot ?? DevicePluginPaths.importStagingRootURL(fileManager: fileManager)
    }

    public func inspect(archiveURL: URL) async throws(DevicePluginInstallError) -> DevicePluginPackageDraft {
        // The staging area is exclusive per import session (the coordinator serializes install/uninstall): anything left across runs is an abandoned unpack,
        // and is cleared entirely before a package enters.
        try? fileManager.removeItem(at: stagingRoot)
        let staging = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw .installFailed("cannot create import staging: \(error)")
        }
        do {
            if (try? archiveURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                // Plugin folder import: copied into the unique root directory in the staging area, then the same validation and placement as zip.
                try await Self.copyFolder(archiveURL, into: staging)
            } else {
                try await Self.extract(archiveURL: archiveURL, into: staging)
            }
        } catch {
            try? fileManager.removeItem(at: stagingRoot)
            throw error
        }
        do {
            let draft = try validateStructure(in: staging)
            try normalizeEntry(for: draft)
            try stripQuarantine(recursivelyAt: draft.stagingDirectory)
            return draft
        } catch let error as DevicePluginInstallError {
            try? fileManager.removeItem(at: stagingRoot)
            throw error
        } catch {
            try? fileManager.removeItem(at: stagingRoot)
            throw .installFailed(String(describing: error))
        }
    }

    public func commit(
        _ draft: DevicePluginPackageDraft,
        replacing existingDirectory: URL?
    ) async throws(DevicePluginInstallError) -> DiscoveredDevicePlugin {
        do {
            try fileManager.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
            let folderName = try targetFolderName(for: draft, in: pluginsDirectory, replacing: existingDirectory)
            let target = pluginsDirectory.appendingPathComponent(folderName, isDirectory: true)
            if let existingDirectory {
                // Replacement = directory swap: the old directory is first moved to a hidden side location, and when placing the new directory fails it is restored
                // as it was; after placement succeeds the side location has no owner, and a failed delete only leaves a hidden directory without affecting the result.
                let aside = pluginsDirectory
                    .appendingPathComponent(".replacing-\(UUID().uuidString)", isDirectory: true)
                try fileManager.moveItem(at: existingDirectory, to: aside)
                do {
                    try fileManager.moveItem(at: draft.stagingDirectory, to: target)
                } catch {
                    try? fileManager.moveItem(at: aside, to: existingDirectory)
                    throw error
                }
                try? fileManager.removeItem(at: aside)
            } else {
                try fileManager.moveItem(at: draft.stagingDirectory, to: target)
            }
            // After placement completes only an empty shell remains in the staging area, and it is removed along with the whole root.
            try? fileManager.removeItem(at: stagingRoot)
            return DiscoveredDevicePlugin(manifest: draft.manifest, directory: target)
        } catch let error as DevicePluginInstallError {
            throw error
        } catch {
            throw .installFailed(String(describing: error))
        }
    }

    public func uninstall(directory: URL, pluginID: String) async throws(DevicePluginInstallError) {
        // Install directory + hosted configuration (ADR 0007 decision 4 -- private data a plugin writes elsewhere does not widen
        // the hosting); the enablement state record is removed separately by the asset and configuration at uninstall.
        do {
            try fileManager.removeItem(at: directory)
            let configFile = configDirectory
                .appendingPathComponent("\(pluginID).json", isDirectory: false)
            if fileManager.fileExists(atPath: configFile.path) {
                try fileManager.removeItem(at: configFile)
            }
        } catch {
            throw .installFailed(String(describing: error))
        }
    }

    public func archive(
        pluginDirectory: URL,
        to destinationURL: URL
    ) async throws(DevicePluginInstallError) {
        do {
            try fileManager.createDirectory(
                at: destinationURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            // --keepParent: the package keeps the "exactly one root directory" shape, matching the structure validation on the import side.
            process.arguments = [
                "-c", "-k", "--sequesterRsrc", "--keepParent",
                pluginDirectory.path, destinationURL.path]
            try process.run()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, DevicePluginInstallError>) in
                process.terminationHandler = { terminated in
                    if terminated.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: .installFailed(
                            "ditto archive exited with status \(terminated.terminationStatus)"))
                    }
                }
            }
        } catch let error as DevicePluginInstallError {
            throw error
        } catch {
            throw .installFailed(String(describing: error))
        }
    }

    // MARK: - Unpacking and validation

    private static func extract(
        archiveURL: URL,
        into destination: URL
    ) async throws(DevicePluginInstallError) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archiveURL.path, destination.path]
        do {
            try process.run()
        } catch {
            throw .archiveUnreadable(String(describing: error))
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, DevicePluginInstallError>) in
            process.terminationHandler = { terminated in
                if terminated.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: .archiveUnreadable(
                        "ditto exited with status \(terminated.terminationStatus)"))
                }
            }
        }
    }

    /// Copies with ditto (the same tool as unpacking: keeps executable bits and symbolic links); the source folder is kept as is.
    private static func copyFolder(_ folder: URL, into staging: URL) async throws(DevicePluginInstallError) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [folder.path, staging.appendingPathComponent(folder.lastPathComponent, isDirectory: true).path]
        do {
            try process.run()
        } catch {
            throw .archiveUnreadable(String(describing: error))
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, DevicePluginInstallError>) in
            process.terminationHandler = { terminated in
                if terminated.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: .archiveUnreadable(
                        "ditto copy exited with status \(terminated.terminationStatus)"))
                }
            }
        }
    }

    /// Structure and manifest validation: exactly one root directory, valid manifest -- version is required at
    /// manifest parsing, the same rule as the scan surface.
    private func validateStructure(in staging: URL) throws(DevicePluginInstallError) -> DevicePluginPackageDraft {
        let entries = (try? fileManager.contentsOfDirectory(
            at: staging, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
        guard entries.count == 1,
              (try? entries[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else {
            throw .invalidStructure("archive must contain exactly one root folder")
        }
        let root = entries[0]
        switch DevicePluginManifestReader.outcome(for: root) {
        case .failed(_, let error):
            throw .invalidManifest(error)
        case .loaded(let plugin):
            return DevicePluginPackageDraft(manifest: plugin.manifest, stagingDirectory: root)
        }
    }

    /// Placement directory name: replacement reuses the original directory (an upgrade does not change the drop path); a new install takes the package root directory name,
    /// and when it is taken by another plugin a sequence number is added to avoid it -- identity is by manifest id, and the directory name does not carry identity.
    private func targetFolderName(
        for draft: DevicePluginPackageDraft,
        in pluginsDirectory: URL,
        replacing existingDirectory: URL?
    ) throws -> String {
        if let existingDirectory {
            return existingDirectory.lastPathComponent
        }
        let base = draft.stagingDirectory.lastPathComponent
        guard fileManager.fileExists(atPath: pluginsDirectory.appendingPathComponent(base).path) else {
            return base
        }
        var index = 2
        while fileManager.fileExists(
            atPath: pluginsDirectory.appendingPathComponent("\(base)-\(index)").path) {
            index += 1
        }
        return "\(base)-\(index)"
    }

    /// Entry check and executable-bit normalization. The entry must not escape the plugin directory via a symbolic link (the other
    /// symbolic links in the package are not audited -- plugins are installed on user trust, ADR 0007 decision 4); cross-platform zip
    /// tools often lose `+x`, so only the execute bit is added and read permission is not overwritten.
    private func normalizeEntry(for draft: DevicePluginPackageDraft) throws(DevicePluginInstallError) {
        let entry = draft.stagingDirectory.appendingPathComponent(draft.manifest.entry, isDirectory: false)
        // A missing entry is a defect of the package itself and the import gate rejects it; only environment dependencies (engine, version satisfaction)
        // are allowed to be left to startup-time diagnostics. This check must precede the escape check: resolvingSymlinksInPath
        // does not resolve the tail of a nonexistent path, so a prefix comparison with a missing entry would falsely report an escape.
        guard fileManager.fileExists(atPath: entry.path) else {
            throw .invalidStructure("entry \(draft.manifest.entry) not found in the package")
        }
        let rootPath = draft.stagingDirectory.resolvingSymlinksInPath().path
        let resolvedPath = entry.resolvingSymlinksInPath().path
        guard resolvedPath == rootPath || resolvedPath.hasPrefix(rootPath + "/") else {
            throw .invalidStructure("entry must resolve inside the plugin folder")
        }
        // A symbolic-link entry uses the target's own permission bits, without normalization.
        guard (try? entry.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return }
        guard let attributes = try? fileManager.attributesOfItem(atPath: entry.path),
              let permissions = attributes[.posixPermissions] as? Int,
              permissions & 0o111 == 0 else { return }
        try? fileManager.setAttributes([.posixPermissions: permissions | 0o111], ofItemAtPath: entry.path)
    }

    /// Recursively strips quarantine: attributes of a zip downloaded from the network land on disk with the files after unpacking, and if not stripped the first
    /// spawn is killed by Gatekeeper. Removal failing when the attribute does not exist is normal; the return value is ignored.
    private func stripQuarantine(recursivelyAt root: URL) throws {
        removexattr(root.path, "com.apple.quarantine", 0)
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else {
            return
        }
        for case let url as URL in enumerator {
            removexattr(url.path, "com.apple.quarantine", 0)
        }
    }
}
