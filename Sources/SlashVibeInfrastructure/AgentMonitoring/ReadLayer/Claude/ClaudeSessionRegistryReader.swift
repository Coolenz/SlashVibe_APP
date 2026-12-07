import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Single-entry parse result of the Claude Code session registry.
public struct ClaudeSessionRegistryEntry: Sendable, Equatable {
    public let pid: Int32
    public let productSessionID: String
    /// Entry-lineage marker self-reported by the process (entry `entrypoint`; the writer passes the environment variable
    /// `CLAUDE_CODE_ENTRYPOINT` through verbatim — terminal interactive `"cli"`, desktop `"claude-desktop(-3p)"`,
    /// the SDK one-shot `"sdk-cli"` family, etc.; for the full calibrated value domain see design/agents/claude.md "Headless entry
    /// filter"). Basis for headless filtering; unknown values are let through (blacklist policy, to avoid wrongly killing
    /// future legitimate entries).
    public let entrypoint: String?
    /// Session kind self-declared by the upstream (entry `kind`): `interactive` / `bg` (background task) /
    /// `daemon` / `daemon-worker`. The holding judgment excludes the latter three; `-p` headless does not set this marker,
    /// so headless cannot be blocked by kind.
    public let kind: String?
    /// CLI version that wrote the entry (entry `version`). Takes no part in judgment, for drift observation —
    /// value-domain or version drift hints that the filter calibration may lag upstream.
    public let version: String?
    /// Session start time (entry `startedAt`, epoch ms). When missing, the PID reuse consistency check is skipped.
    public let startedAt: Date?
    /// Session working directory (entry `cwd`). The registry source derives the transcript path from it
    /// (`~/.claude/projects/<munged-cwd>/<sessionId>.jsonl`).
    public let cwd: String?
    /// Entry's most recent update time (entry `updatedAt`, epoch ms), used by the registry source as the manifest stream's
    /// most recent activity time; falls back to `startedAt` when missing.
    public let updatedAt: Date?
    /// Session name (entry `name`, written after a GUI / user rename), the fallback value for the manifest stream title.
    public let name: String?

    public init(
        pid: Int32,
        productSessionID: String,
        entrypoint: String?,
        startedAt: Date?,
        cwd: String? = nil,
        updatedAt: Date? = nil,
        name: String? = nil,
        kind: String? = nil,
        version: String? = nil
    ) {
        self.pid = pid
        self.productSessionID = productSessionID
        self.entrypoint = entrypoint
        self.startedAt = startedAt
        self.cwd = cwd
        self.updatedAt = updatedAt
        self.name = name
        self.kind = kind
        self.version = version
    }
}

/// Reads the live session registry Claude Code maintains itself (`~/.claude/sessions/<pid>.json`).
///
/// This directory consists of Claude Code internal files with no compatibility promise, so this reader only parses defensively:
/// - The file name must be `<pid>.json`, others are ignored;
/// - A single-file parse failure drops only that entry and does not drag down the whole round;
/// - The "availability" three states are distinguished by the caller from the return value: directory missing or **entries exist but all fail to parse**
///   → `available == false` (treated as a version format change, weak signals are not admitted); directory present and parseable
///   (including zero entries = there really are no claude sessions now) → `available == true`.
///
/// Entry authenticity is not verified in this type: orphan entries (left by SIGKILL) and PID reuse are cross-validated by the consumer against
/// the live process set and kernel start time.
public struct ClaudeSessionRegistryReader: @unchecked Sendable {

    private let directoryURL: URL
    private let fileManager: FileManager

    public init(
        directoryURL: URL = AgentMonitorPaths.claudeSessionsRegistryDirectoryURL(),
        fileManager: FileManager = .default
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
    }

    /// Read all parseable entries. `available == false` means the registry as a whole is unavailable.
    public func readEntries() -> ClaudeSessionRegistrySnapshot {
        guard let files = try? fileManager.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            // Directory does not exist (older Claude Code) → unavailable.
            return .unavailable
        }

        var entries: [ClaudeSessionRegistryEntry] = []
        var seenAnyEntryFile = false
        for file in files where file.pathExtension == "json" && isPIDFilename(file) {
            seenAnyEntryFile = true
            if let entry = Self.parseEntry(at: file) {
                entries.append(entry)
            }
        }
        if seenAnyEntryFile && entries.isEmpty {
            // Entries files exist but all fail to parse → treated as a format change, unavailable.
            return .unavailable
        }
        return ClaudeSessionRegistrySnapshot(entries: entries, available: true)
    }

    private func isPIDFilename(_ url: URL) -> Bool {
        Int32(url.deletingPathExtension().lastPathComponent) != nil
    }

    /// Single-entry parse: returns nil if the structure does not match. All fields are handled as "degrade when missing", and it never throws.
    static func parseEntry(at url: URL) -> ClaudeSessionRegistryEntry? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        // sessionId is the core of the ownership relation, and an entry missing it is discarded; pid may fall back to the file name.
        guard let sessionID = object["sessionId"] as? String, !sessionID.isEmpty else {
            return nil
        }
        let filenamePID = Int32(url.deletingPathExtension().lastPathComponent)
        let pid = (object["pid"] as? Int).flatMap(Int32.init) ?? filenamePID
        guard let pid else { return nil }
        let startedAt = (object["startedAt"] as? Double).map {
            Date(timeIntervalSince1970: $0 / 1_000)
        }
        return ClaudeSessionRegistryEntry(
            pid: pid,
            productSessionID: sessionID,
            entrypoint: object["entrypoint"] as? String,
            startedAt: startedAt,
            cwd: (object["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            updatedAt: (object["updatedAt"] as? Double).map {
                Date(timeIntervalSince1970: $0 / 1_000)
            },
            name: (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            kind: (object["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            version: (object["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}
