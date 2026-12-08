import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// A holding record reported by the TUI plugin (`<state>/opencode-viewers/<pid>.json`, deleted when the TUI exits).
///
/// The writer is `OpenCodePluginTemplates.tui`; the terminal fields share names and meanings with the relay's context allowlist,
/// so `TerminalContextAnchor` can be reused directly to derive the terminal anchor.
public struct OpenCodeViewerRecord: Sendable, Equatable, Decodable {
    public let pid: Int32
    /// TUI process start time (Unix milliseconds, estimated by the plugin as `Date.now() - process.uptime()`).
    public let startedAt: Double
    /// The session being shown; a child-session page is mapped to the top-level session via `session.root` (the child session id is kept when that API is unavailable).
    /// nil for non-session pages such as the home page.
    public let sessionID: String?
    public let tty: String?
    public let termProgram: String?
    public let termSessionId: String?
    public let tmuxPane: String?
    /// Time of the most recent session switch (or TUI start) (Unix milliseconds).
    public let updatedAt: Double

    /// Terminal anchor hosting that TUI; nil when the terminal is unrecognizable (no unreliable anchor is constructed).
    var terminalAnchor: TerminalJumpAnchor? {
        let context = HookInvocationContext(
            bundleIdentifier: nil,
            capturedAt: Date(timeIntervalSince1970: updatedAt / 1_000),
            cwd: nil,
            parentPid: nil,
            termProgram: termProgram,
            termSessionId: termSessionId,
            tmuxPane: tmuxPane,
            tty: tty
        )
        guard case .terminal(let anchor) = TerminalContextAnchor.jumpAnchor(from: context) else { return nil }
        return anchor
    }
}

/// Read surface of OpenCode TUI holding records: shared by jumping (anchor and TUI selection), persisted discovery, and holding evidence.
///
/// Records can become stale: when a TUI is SIGKILLed the plugin cleanup does not run, the file stays in place, and the pid may even be reused.
/// Only records whose "pid is alive and whose kernel start time differs from the reported start time within tolerance" are trusted; stale records are deleted together with
/// their switch command files.
public actor OpenCodeViewerRegistry {
    /// Tolerance between the plugin-estimated start time and the kernel value: the sampling time difference between `process.uptime()` and `Date.now()`
    /// is far smaller than this value.
    static let startTimeTolerance: TimeInterval = 5

    private let directoryURL: URL
    private let launchTime: @Sendable (Int32) -> ProcessLaunchTimeQuery
    private let fileManager: FileManager
    /// The record files already reported as unreadable, each once until it reads again or disappears.
    private var loggedUnreadableRecords: Set<String> = []

    public init(
        directoryURL: URL = AgentMonitorPaths.openCodeViewersDirectoryURL(),
        launchTime: @escaping @Sendable (Int32) -> ProcessLaunchTimeQuery = { ProcessStartTime.query($0) },
        fileManager: FileManager = .default
    ) {
        self.directoryURL = directoryURL
        self.launchTime = launchTime
        self.fileManager = fileManager
    }

    /// Read the directory, validate and clean up stale records, with how the read ended. Records whose query failed (`.unknown`) are
    /// conservatively kept but not trusted. A record that cannot be read is left out and logged once: one file is one TUI, and a TUI
    /// still writing its record is read again next round.
    public func liveRecords() -> AgentRead<[OpenCodeViewerRecord]> {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: directoryURL.path)
        } catch {
            return .unreadable(reason: "directory not listed: \(error.localizedDescription)")
        }
        var live: [OpenCodeViewerRecord] = []
        var unreadable: Set<String> = []
        for name in names where name.hasSuffix(".json") && !name.hasSuffix(".cmd.json") {
            let url = directoryURL.appendingPathComponent(name)
            // The TUI exited between the listing and this read.
            guard fileManager.fileExists(atPath: url.path) else { continue }
            guard let data = fileManager.contents(atPath: url.path),
                  let record = try? JSONDecoder().decode(OpenCodeViewerRecord.self, from: data) else {
                unreadable.insert(name)
                continue
            }
            switch launchTime(record.pid) {
            case .alive(let started)
                where abs(started.timeIntervalSince1970 - record.startedAt / 1_000) <= Self.startTimeTolerance:
                live.append(record)
            case .alive, .gone:
                try? fileManager.removeItem(at: url)
                try? fileManager.removeItem(at: commandURL(pid: record.pid))
            case .unknown:
                continue
            }
        }
        for name in unreadable.subtracting(loggedUnreadableRecords).sorted() {
            SlashVibeLog.log("opencodeViewers record unreadable: \(name)", category: .agent, level: .warning)
        }
        loggedUnreadableRecords = unreadable
        return .read(live)
    }

    /// Jump step one: select the TUI that performs the switch. The TUI showing that session first, otherwise the TUI that most recently switched
    /// sessions (a TUI can switch to sessions of any working directory).
    /// A TUI whose terminal is unrecognizable does not take part. Reads only holding records, not the session database.
    public func jumpTarget(sessionID: String) -> OpenCodeTUIJumpTarget? {
        let candidates = (liveRecords().value ?? [])
            .compactMap { record in record.terminalAnchor.map { (record, $0) } }
            .sorted { $0.0.updatedAt > $1.0.updatedAt }
        guard let (record, anchor) = candidates.first(where: { $0.0.sessionID == sessionID }) ?? candidates.first else {
            return nil
        }
        return OpenCodeTUIJumpTarget(terminal: anchor, commandPath: commandURL(pid: record.pid).path)
    }

    private func commandURL(pid: Int32) -> URL {
        directoryURL.appendingPathComponent("\(pid).cmd.json")
    }
}
