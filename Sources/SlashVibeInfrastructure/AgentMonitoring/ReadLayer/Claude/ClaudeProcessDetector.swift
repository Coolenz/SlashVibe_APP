import Foundation

/// claude CLI process existence detection (the coarse reachability signal of Claude liveness).
///
/// Claude holds no transcript handle (unlike Codex's lsof holding detection, see the
/// `ClaudeEvidenceSource` documentation), and process existence is the "tool is open"
/// signal for the ingress admission gate. The executor is injectable for testing; failure is treated as no process (best-effort, and the growth signal can still
/// judge activity).
public struct ClaudeProcessDetector: Sendable {

    private let pgrepExecutable: URL
    private let runExecutable: @Sendable (URL, [String]) -> String?

    /// Default executor: `Process` runs the command synchronously and collects stdout (pgrep exit 1 = no match, not a failure).
    public static let defaultExecutor: @Sendable (URL, [String]) -> String? = Self.shellOutput

    public init(
        pgrepExecutable: URL = URL(fileURLWithPath: "/usr/bin/pgrep"),
        runExecutable: @escaping @Sendable (URL, [String]) -> String? = ClaudeProcessDetector.defaultExecutor
    ) {
        self.pgrepExecutable = pgrepExecutable
        self.runExecutable = runExecutable
    }

    /// Whether a live `claude` process exists. `pgrep -x claude` matches the binary name exactly,
    /// avoiding unrelated processes (e.g. an editor file name containing claude).
    public func hasLiveProcess() -> Bool {
        !livePIDs().isEmpty
    }

    /// PIDs of all live `claude` processes. Session registry entries must be cross-validated against this set —
    /// an orphan `<pid>.json` left by SIGKILL cannot be trusted just because the file exists.
    public func livePIDs() -> [Int32] {
        guard let output = runExecutable(pgrepExecutable, ["-x", "claude"]) else { return [] }
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    }

    static func shellOutput(executableURL: URL, arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = executableURL
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do { try task.run() } catch { return nil }
        task.waitUntilExit()
        guard task.terminationStatus == 0 || task.terminationStatus == 1 else { return nil }
        // pgrep exit 1 = no match (normal semantics), not a failure.
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
