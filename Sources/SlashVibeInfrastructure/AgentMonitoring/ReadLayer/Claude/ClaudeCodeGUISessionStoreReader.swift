import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Single-entry parse result of the Claude desktop app GUI session store (Code list).
public struct ClaudeCodeGUISessionEntry: Sendable, Equatable {
    /// Local session id (the file's `sessionId` field, shaped like `local_<uuid>`, not the file name).
    public let sessionID: String
    /// Stem of the transcript file name (`~/.claude/projects/<munged-cwd>/<cliSessionId>.jsonl`)
    /// — an ownership key isomorphic to the ingress sessionKey / registry productSessionID.
    public let cliSessionID: String
    public let title: String?
    public let cwd: String?
    /// GUI store `lastFocusedAt` (epoch ms): the session interaction stamp, written only on navigation entry
    /// (calibrated against the yellow-dot recording). The GUI store source delivers the viewed signal based on it.
    public let lastFocusedAt: Date?
    /// GUI store `lastActivityAt` (epoch ms): the provider's native most-recent activity time.
    public let lastActivityAt: Date?
    /// GUI store `createdAt` (epoch ms): session creation time — the fact source of the GUI-only discovery claim's
    /// `occurredAt` (the `AgentPresenceClaim.occurredAt` convention = the session's real
    /// start time).
    public let createdAt: Date?
    /// Archive flag of the GUI Code list; archived sessions are excluded on read (aligned with Codex archived).
    public let isArchived: Bool
    /// GUI session file path (`local_*.json`) — shared by transcript tailing and location for GUI-only discovery
    /// and the session→file mapping of the liveness evidence source.
    public let fileURL: URL

    public init(
        sessionID: String,
        cliSessionID: String,
        title: String?,
        cwd: String?,
        lastFocusedAt: Date? = nil,
        lastActivityAt: Date? = nil,
        createdAt: Date? = nil,
        isArchived: Bool,
        fileURL: URL
    ) {
        self.sessionID = sessionID
        self.cliSessionID = cliSessionID
        self.title = title
        self.cwd = cwd
        self.lastFocusedAt = lastFocusedAt
        self.lastActivityAt = lastActivityAt
        self.createdAt = createdAt
        self.isArchived = isArchived
        self.fileURL = fileURL
    }
}

/// The complete output of one round of reading the GUI session store.
public struct ClaudeGUISessionStoreSnapshot: Sendable, Equatable {
    /// The Code list sessions of the read. `readSessions()` leaves archived ones out; `readAllSessions()` and the owners' snapshot
    /// port include them, and a consumer that needs the unarchived list filters on `isArchived`.
    public let entries: [ClaudeCodeGUISessionEntry]
    /// Overall availability of the store: directory missing/unreadable → false (GUI not used or version changed),
    /// and the caller handles it as an "empty member set" without throwing.
    public let available: Bool

    public init(entries: [ClaudeCodeGUISessionEntry], available: Bool) {
        self.entries = entries
        self.available = available
    }
}

/// Reads the Claude desktop app's GUI session store
/// (`~/Library/Application Support/Claude-3p/claude-code-sessions/
/// <accountUuid>/<orgUuid>/local_*.json`).
///
/// This directory consists of internal files of the Claude desktop app with no compatibility promise, so this reader only parses defensively:
/// - The two-level subdirectories (account/org) are enumerated level by level, without assuming a fixed depth;
/// - A single-file parse failure drops only that entry and does not drag down the whole round;
/// - Archived sessions (`isArchived == true`) are excluded — aligned with Codex archive semantics, sessions removed
///   from the list take no part in the reachability judgment;
/// - Directory missing → `available == false` (same semantics as `ClaudeSessionRegistryReader`).
///
/// The CoWork list lives in `local-agent-mode-sessions/` (separate sandbox), outside this reader's
/// scan scope — the path is pinned, so isolation needs no filtering logic.
public struct ClaudeCodeGUISessionStoreReader: @unchecked Sendable {

    private let directoryURL: URL
    private let fileManager: FileManager

    public init(
        directoryURL: URL,
        fileManager: FileManager = .default
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
    }

    /// Read all Code list sessions (unarchived). `available == false` means the store as a whole is unavailable.
    public func readSessions() -> ClaudeGUISessionStoreSnapshot {
        let snapshot = readAllSessions()
        return ClaudeGUISessionStoreSnapshot(
            entries: snapshot.entries.filter { !$0.isArchived },
            available: snapshot.available
        )
    }

    /// Read all sessions (including archived). Archiving is the only removal signal of the manifest stream, and the GUI store source needs to see
    /// archived entries to deliver "archived" to consumers; existing consumers (liveness / anchor derivation /
    /// jump executor) keep using the unarchived view of `readSessions()`.
    public func readAllSessions() -> ClaudeGUISessionStoreSnapshot {
        guard let accountDirs = try? fileManager.contentsOfDirectory(
            at: directoryURL, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else {
            return ClaudeGUISessionStoreSnapshot(entries: [], available: false)
        }

        var entries: [ClaudeCodeGUISessionEntry] = []
        for accountDir in accountDirs {
            guard (try? accountDir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let orgDirs = try? fileManager.contentsOfDirectory(
                    at: accountDir, includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]) else {
                continue
            }
            for orgDir in orgDirs {
                guard (try? orgDir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                      let files = try? fileManager.contentsOfDirectory(
                        at: orgDir, includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]) else {
                    continue
                }
                for file in files where file.lastPathComponent.hasPrefix("local_")
                    && file.pathExtension == "json" {
                    if let entry = Self.parseEntry(at: file) {
                        entries.append(entry)
                    }
                }
            }
        }
        return ClaudeGUISessionStoreSnapshot(entries: entries, available: true)
    }

    /// `local_<uuid>` → `<uuid>`; no `local_` prefix or empty after stripping → nil.
    ///
    /// jump fire semantics (GUI store source snapshot port `guiFireSessionID`):
    /// `claude://resume?session=<id>` goes through `importCliSession`,
    /// whose de-dup key is `local_ + <id>`; the in-memory key of a GUI-launched session is its own
    /// `sessionId` (`local_<uuid-A>`), which is a different uuid from `cliSessionId` (`<uuid-B>`).
    /// Only passing the prefix-stripped GUI `sessionId`, `<uuid-A>`, hits the de-dup →
    /// focuses the existing session; passing `cliSessionId` triggers an import that creates a new one (an extra
    /// "General coding session" duplicate, verified by comparison).
    static func stripLocalPrefix(_ sessionID: String) -> String? {
        guard sessionID.hasPrefix("local_") else { return nil }
        let stripped = String(sessionID.dropFirst("local_".count))
        return stripped.isEmpty ? nil : stripped
    }

    /// Single-entry parse: returns nil if the structure does not match. All fields "degrade when missing" and never throw.
    static func parseEntry(at url: URL) -> ClaudeCodeGUISessionEntry? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        // cliSessionId is the ownership key, and an entry missing it is discarded; title / cwd may be missing.
        guard let cliSessionID = object["cliSessionId"] as? String, !cliSessionID.isEmpty else {
            return nil
        }
        return ClaudeCodeGUISessionEntry(
            sessionID: object["sessionId"] as? String ?? "",
            cliSessionID: cliSessionID,
            title: (object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            cwd: (object["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            lastFocusedAt: Self.epochMilliseconds(object["lastFocusedAt"]),
            lastActivityAt: Self.epochMilliseconds(object["lastActivityAt"]),
            createdAt: Self.epochMilliseconds(object["createdAt"]),
            isArchived: object["isArchived"] as? Bool ?? false,
            fileURL: url
        )
    }

    /// GUI store time field (epoch ms) → Date. Same approach as `startedAt` in the registry reader.
    static func epochMilliseconds(_ value: Any?) -> Date? {
        (value as? Double).map { Date(timeIntervalSince1970: $0 / 1_000) }
    }
}
