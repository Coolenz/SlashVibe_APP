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
/// - The outcome of a read is an `AgentRead`: a missing directory is `missing` (no CLI session has written one, or the CLI version
///   keeps none); entry files that exist and none parses are `unreadable` (a format change); a directory that lists, with zero
///   entries included, is `read`.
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

    /// Read all parseable entries, with how the read ended.
    public func readEntries() -> AgentRead<[ClaudeSessionRegistryEntry]> {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        let files: [URL]
        do {
            files = try fileManager.contentsOfDirectory(
                at: directoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch {
            return .unreadable(reason: "directory not listed: \(error.localizedDescription)")
        }

        var entries: [ClaudeSessionRegistryEntry] = []
        var entryFileCount = 0
        for file in files where file.pathExtension == "json" && isPIDFilename(file) {
            entryFileCount += 1
            if let entry = Self.parseEntry(at: file) {
                entries.append(entry)
            }
        }
        if entryFileCount > 0, entries.isEmpty {
            return .unreadable(reason: "\(entryFileCount) entry files, none parses")
        }
        return .read(entries)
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
