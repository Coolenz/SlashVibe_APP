import Foundation
import SlashVibeDomain

/// Package installer: DMG → mount → verify (codesign integrity + notarization + TeamID + bundle id,
/// anchored on the currently running App) → swap-replace if writable, otherwise copy to a staging area and fall back to manual drag.
/// Version newer/older judgment is not in this layer (Application decides what to install from `AppUpdateEntry`);
/// result types are in SlashVibeDomain `UpdateExecution.swift`.
public struct AppPackageInstaller: AppPackageInstallPort {
    private let manualStagingDirectory: URL

    /// manualStagingDirectory: destination for copying the new .app when not writable and falling back (default staging area manual/).
    public init(manualStagingDirectory: URL = UpdateStagingPaths.updatesDirectoryURL()
        .appendingPathComponent("manual", isDirectory: true)) {
        self.manualStagingDirectory = manualStagingDirectory
    }

    public func install(fromDMG dmgURL: URL, currentAppURL: URL) async throws -> AppPackageInstallOutcome {
        let mountPoint = try await attach(dmgURL: dmgURL)
        var mounted = true
        defer {
            // Unmount failure does not block the main flow (the volume disappears with DMG deletion/restart); best effort only.
            if mounted {
                detach(mountPoint: mountPoint)
            }
        }

        let newAppURL = try findApp(at: mountPoint)
        let anchor = try await resolveAnchor(currentAppURL: currentAppURL)
        try await verify(newAppURL: newAppURL, against: anchor)
        return try await swapIntoPlace(newAppURL: newAppURL, currentAppURL: currentAppURL)
    }

    // MARK: - Mount

    private func attach(dmgURL: URL) async throws -> URL {
        let result = try await Self.runProcess(
            "/usr/bin/hdiutil",
            arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-plist"]
        )
        guard result.status == 0,
              let mountPoint = DmgMountPointParser.mountPoint(fromPlist: result.stdout) else {
            throw AppPackageInstallError.dmgMountFailed(
                "hdiutil exit \(result.status): \(String(data: result.stderr, encoding: .utf8) ?? "")")
        }
        return mountPoint
    }

    private func detach(mountPoint: URL) {
        Task.detached(priority: .utility) {
            _ = try? await Self.runProcess("/usr/bin/hdiutil", arguments: ["detach", mountPoint.path, "-quiet"])
        }
    }

    private func findApp(at mountPoint: URL) throws -> URL {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: mountPoint, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        guard let app = entries.first(where: { $0.pathExtension == "app" && hasDirectoryPath($0) }) else {
            throw AppPackageInstallError.appNotFound(mountPoint: mountPoint)
        }
        return app
    }

    private func hasDirectoryPath(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    // MARK: - Verify

    private struct IdentityAnchor {
        let bundleID: String
        let teamID: String
    }

    /// The verification anchor is derived on the spot from the currently running App: bundle id read from Info.plist, TeamID read from its own signature chain,
    /// not cached on disk — drift between the anchor and the running instance would make verification meaningless.
    private func resolveAnchor(currentAppURL: URL) async throws -> IdentityAnchor {
        let infoPlistURL = currentAppURL.appendingPathComponent("Contents/Info.plist")
        guard let infoPlist = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: infoPlist, format: nil),
              let bundleID = (plist as? [String: Any])?["CFBundleIdentifier"] as? String,
              !bundleID.isEmpty else {
            throw AppPackageInstallError.verificationFailed("current app bundle id unreadable at \(currentAppURL.path)")
        }

        let display = try await Self.runProcess(
            "/usr/bin/codesign", arguments: ["-d", "--verbose=4", currentAppURL.path])
        guard display.status == 0,
              let teamID = Self.teamID(fromCodesignDisplay: display) else {
            throw AppPackageInstallError.verificationFailed(
                "current app TeamID unreadable (codesign exit \(display.status))")
        }
        return IdentityAnchor(bundleID: bundleID, teamID: teamID)
    }

    private func verify(newAppURL: URL, against anchor: IdentityAnchor) async throws {
        let infoPlistURL = newAppURL.appendingPathComponent("Contents/Info.plist")
        guard let infoPlist = try? Data(contentsOf: infoPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: infoPlist, format: nil),
              let bundleID = (plist as? [String: Any])?["CFBundleIdentifier"] as? String,
              bundleID == anchor.bundleID else {
            throw AppPackageInstallError.verificationFailed(
                "bundle id mismatch: expected \(anchor.bundleID) at \(newAppURL.path)")
        }

        let seal = try await Self.runProcess(
            "/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", "--verbose=2", newAppURL.path])
        guard seal.status == 0 else {
            throw AppPackageInstallError.verificationFailed(
                "codesign verify exit \(seal.status): \(String(data: seal.stderr, encoding: .utf8) ?? "")")
        }

        let display = try await Self.runProcess(
            "/usr/bin/codesign", arguments: ["-d", "--verbose=4", newAppURL.path])
        guard display.status == 0,
              let teamID = Self.teamID(fromCodesignDisplay: display),
              teamID == anchor.teamID else {
            throw AppPackageInstallError.verificationFailed(
                "TeamID mismatch: expected \(anchor.teamID) at \(newAppURL.path)")
        }

        // Notarization check must pass: a Developer ID package that is not notarized is blocked by Gatekeeper on first launch,
        // so even a successful replacement would install a version that cannot be opened.
        let assessment = try await Self.runProcess(
            "/usr/sbin/spctl", arguments: ["--assess", "--type", "execute", "--verbose", newAppURL.path])
        let assessmentOutput = (String(data: assessment.stdout, encoding: .utf8) ?? "")
            + (String(data: assessment.stderr, encoding: .utf8) ?? "")
        guard assessment.status == 0, assessmentOutput.contains("Notarized Developer ID") else {
            throw AppPackageInstallError.verificationFailed(
                "notarization assessment failed (exit \(assessment.status)): \(assessmentOutput)")
        }
    }

    // MARK: - Replace

    func swapIntoPlace(newAppURL: URL, currentAppURL: URL) async throws -> AppPackageInstallOutcome {
        let fileManager = FileManager.default
        let parent = currentAppURL.deletingLastPathComponent()

        // Permission bits are unreliable (admin-directory owner checks disagree with actual write access); measure with a probe file.
        guard isDirectoryWritable(parent) else {
            let guidanceURL = manualStagingDirectory
                .appendingPathComponent(currentAppURL.lastPathComponent, isDirectory: true)
            if fileManager.fileExists(atPath: guidanceURL.path) {
                try fileManager.removeItem(at: guidanceURL)
            }
            try fileManager.createDirectory(
                at: guidanceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Copy rather than move: the source is on a read-only volume, and a failure can be retried for the whole directory.
            try fileManager.copyItem(at: newAppURL, to: guidanceURL)
            return .manualDragRequired(appURL: guidanceURL)
        }

        // The new package is on a read-only mounted volume: cross-volume move = copy + delete source, and deleting the source on a read-only volume always fails,
        // and on failure the new package is already half-placed at the destination and rollback of the old package is blocked. Copy the whole package to the destination's parent directory first,
        // then everything goes through same-volume rename, leaving the swap window with only two atomic renames.
        let incomingURL = parent.appendingPathComponent(
            "\(currentAppURL.lastPathComponent).incoming-\(UUID().uuidString)")
        do {
            try fileManager.copyItem(at: newAppURL, to: incomingURL)
        } catch {
            throw AppPackageInstallError.installFailed(
                "copy from mount failed: \(error.localizedDescription)")
        }

        let backupURL = parent.appendingPathComponent(
            "\(currentAppURL.lastPathComponent).backup-\(UUID().uuidString)")
        do {
            try fileManager.moveItem(at: currentAppURL, to: backupURL)
        } catch {
            try? fileManager.removeItem(at: incomingURL)
            throw AppPackageInstallError.installFailed("swap failed: \(error.localizedDescription)")
        }
        do {
            try fileManager.moveItem(at: incomingURL, to: currentAppURL)
        } catch {
            // Rollback: old package back to its place, candidate copy cleaned up, download staging remains so it can be retried.
            try? fileManager.moveItem(at: backupURL, to: currentAppURL)
            try? fileManager.removeItem(at: incomingURL)
            throw AppPackageInstallError.installFailed("swap failed: \(error.localizedDescription)")
        }
        // A failed backup cleanup only takes up disk space and does not break correctness (next install/cleanup is the fallback).
        try? fileManager.removeItem(at: backupURL)
        return .installed(appURL: currentAppURL)
    }

    private func isDirectoryWritable(_ directory: URL) -> Bool {
        let probe = directory.appendingPathComponent(".slashvibe-write-probe-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else {
            return false
        }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    // MARK: - Process

    /// The detail output of `codesign -d` (TeamIdentifier=/Authority=) actually goes to stderr,
    /// stdout is always empty; parse the two streams merged, with the TeamIdentifier line taking priority (see CodesignAuthorityParser).
    static func teamID(fromCodesignDisplay display: (status: Int32, stdout: Data, stderr: Data)) -> String? {
        let combined = (String(data: display.stdout, encoding: .utf8) ?? "")
            + (String(data: display.stderr, encoding: .utf8) ?? "")
        return CodesignAuthorityParser.teamID(fromVerboseOutput: combined)
    }

    /// External tool calls all go through a detached task: waitUntilExit blocks the thread,
    /// which must not land on the cooperative thread pool. The output volume (KB) will not overflow the pipe buffer.
    private static func runProcess(
        _ launchPath: String,
        arguments: [String]
    ) async throws -> (status: Int32, stdout: Data, stderr: Data) {
        try await Task.detached(priority: .utility) { () -> (Int32, Data, Data) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launchPath)
            process.arguments = arguments
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            do {
                try process.run()
            } catch {
                return (-1, Data(), Data(error.localizedDescription.utf8))
            }
            process.waitUntilExit()
            let stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let stderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            return (process.terminationStatus, stdout, stderr)
        }.value
    }
}

/// `hdiutil attach -plist` output parsing: the first non-empty mount-point in the system-entities array.
enum DmgMountPointParser {
    static func mountPoint(fromPlist data: Data) -> URL? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let entities = (plist as? [String: Any])?["system-entities"] as? [[String: Any]] else {
            return nil
        }
        for entity in entities {
            if let mountPoint = entity["mount-point"] as? String, !mountPoint.isEmpty {
                return URL(fileURLWithPath: mountPoint)
            }
        }
        return nil
    }
}

/// codesign `-d --verbose=4` output parsing: prefer reading `TeamIdentifier=` directly;
/// when that line is absent, fall back to the value in parentheses of the first `Authority=... (TEAMID)` (an ad-hoc signature has
/// `TeamIdentifier=not set`; if neither path matches → nil, and the caller treats it as unable to anchor).
enum CodesignAuthorityParser {
    static func teamID(fromVerboseOutput output: String) -> String? {
        if let range = output.range(of: #"TeamIdentifier=([A-Z0-9]{10})"#, options: .regularExpression) {
            return String(output[range].dropFirst("TeamIdentifier=".count))
        }
        guard let range = output.range(of: #"Authority=[^\n]*\(([A-Z0-9]{10})\)"#,
                                       options: .regularExpression) else {
            return nil
        }
        let match = output[range]
        guard let open = match.lastIndex(of: "("), let close = match.lastIndex(of: ")"),
              open < close else { return nil }
        return String(match[match.index(after: open)..<close])
    }
}
