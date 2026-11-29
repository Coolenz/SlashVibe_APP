import Darwin
import Foundation

/// Relay binary deployer — copies the relay binary from the app bundle to a fixed location on disk.
///
/// Single location shared by all providers (the relay distinguishes providers via `--source`):
/// `<App data directory>/hook-relay` (`AppSupportPaths.root`).
///
/// Deployment is atomic (same-volume temp + rename), idempotent (always overwrite to guarantee the latest version), executable (0o755),
/// and quarantine-free (removexattr `com.apple.quarantine`, otherwise Gatekeeper blocks provider invocation).
public enum RelayBinaryDeployer {

    public struct Spec: Sendable {
        public let bundledURL: URL       // Bundle.main → Helpers/hook-relay
        public let destinationURL: URL  // <App data directory>/hook-relay

        public init(bundledURL: URL, destinationURL: URL) {
            self.bundledURL = bundledURL
            self.destinationURL = destinationURL
        }
    }

    public enum DeployError: Error, Equatable {
        case bundledBinaryMissing
        case tempCopyFailed
        case chmodFailed
        case replaceFailed
    }

    /// Deploy the relay binary to destinationURL. Idempotent: still overwrites when already deployed with identical content, guaranteeing the latest version.
    public static func deploy(_ spec: Spec, fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: spec.bundledURL.path) else {
            throw DeployError.bundledBinaryMissing
        }

        let destDir = spec.destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

        // Same-directory temp (guarantees same-volume atomic rename), with a pid suffix to avoid collisions.
        let tempURL = destDir.appendingPathComponent("hook-relay.\(getpid()).tmp")

        do {
            if fileManager.fileExists(atPath: tempURL.path) {
                try fileManager.removeItem(at: tempURL)
            }
            try fileManager.copyItem(at: spec.bundledURL, to: tempURL)
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw DeployError.tempCopyFailed
        }

        func cleanup() { try? fileManager.removeItem(at: tempURL) }

        guard chmod(tempURL.path, 0o755) == 0 else {
            cleanup()
            throw DeployError.chmodFailed
        }
        removeQuarantine(at: tempURL.path)

        do {
            if fileManager.fileExists(atPath: spec.destinationURL.path) {
                _ = try fileManager.replaceItemAt(spec.destinationURL, withItemAt: tempURL)
            } else {
                try fileManager.moveItem(at: tempURL, to: spec.destinationURL)
            }
        } catch {
            cleanup()
            throw DeployError.replaceFailed
        }

        // Safety: chmod + removexattr once more on the final path.
        _ = chmod(spec.destinationURL.path, 0o755)
        removeQuarantine(at: spec.destinationURL.path)
    }

    /// Remove the `com.apple.quarantine` xattr, otherwise Gatekeeper may block the provider's relay call.
    private static func removeQuarantine(at path: String) {
        removexattr(path, "com.apple.quarantine", 0)
    }
}
