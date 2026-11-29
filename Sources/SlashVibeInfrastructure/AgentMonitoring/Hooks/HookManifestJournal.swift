import Foundation
import SlashVibeDeviceProtocols

/// Hook manifest store — SlashVibe's self-record of what it installed.
///
/// The manifest is not the source of truth for provider config (that is in the provider config file); it is SlashVibe's own memory:
/// uninstall location, install time/version diagnostics, drift detection (manifest says N events should exist, config has fewer → drift).
/// Persisted in SlashVibe's own directory, not polluting the provider directory. save is an atomic write; load/remove are idempotent.
public enum HookManifestJournal {

    /// Install manifest.
    public struct Manifest: Codable, Equatable, Sendable {
        public struct Entry: Codable, Equatable, Sendable {
            public let provider: String
            public let configPath: String
            public let relayPath: String
            public let socketPath: String
            public let hookCommand: String
            public let managedEvents: [String]
            public let installedAt: Date
            /// Non-nil = the most recent install / trust reassertion ended with "trust pending" (the version gate blocked,
            /// config.toml could not be written). Health patrol uses this to exempt the provider from trust-drift judgment.
            public let trustPendingReason: String?

            public init(
                provider: String,
                configPath: String,
                relayPath: String,
                socketPath: String,
                hookCommand: String,
                managedEvents: [String],
                installedAt: Date,
                trustPendingReason: String? = nil
            ) {
                self.provider = provider
                self.configPath = configPath
                self.relayPath = relayPath
                self.socketPath = socketPath
                self.hookCommand = hookCommand
                self.managedEvents = managedEvents
                self.installedAt = installedAt
                self.trustPendingReason = trustPendingReason
            }

            /// Sole entry point to refresh the pending marker after trust reassertion: pass nil on success (resume patrol verification),
            /// pass the reason text on failure (keep the exemption).
            public func withTrustPendingReason(_ text: String?) -> Entry {
                Entry(
                    provider: provider,
                    configPath: configPath,
                    relayPath: relayPath,
                    socketPath: socketPath,
                    hookCommand: hookCommand,
                    managedEvents: managedEvents,
                    installedAt: installedAt,
                    trustPendingReason: text
                )
            }
        }

        public let version: Int
        public let slashvibeVersion: String
        public let installedAt: Date
        public let entries: [Entry]

        public init(version: Int, slashvibeVersion: String, installedAt: Date, entries: [Entry]) {
            self.version = version
            self.slashvibeVersion = slashvibeVersion
            self.installedAt = installedAt
            self.entries = entries
        }
    }

    /// Read the manifest. File does not exist → nil; parse failure → nil (log to stderr).
    public static func load(url: URL, fileManager: FileManager = .default) -> Manifest? {
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(Manifest.self, from: data) else {
            FileHandle.standardError.write("slashvibe-hook-manifest: failed to parse \(url.path)\n".data(using: .utf8)!)
            return nil
        }
        return manifest
    }

    /// Atomically write the manifest (temp + rename), overwriting. Idempotent.
    public static func save(_ manifest: Manifest, url: URL, fileManager: FileManager = .default) throws {
        let dir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)

        // Atomic write: write to temp, then rename to overwrite.
        let tempURL = dir.appendingPathComponent("hook-manifest.\(getpid()).tmp")
        if fileManager.fileExists(atPath: tempURL.path) {
            try fileManager.removeItem(at: tempURL)
        }
        try data.write(to: tempURL, options: .atomic)
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: url)
        }
    }
}
