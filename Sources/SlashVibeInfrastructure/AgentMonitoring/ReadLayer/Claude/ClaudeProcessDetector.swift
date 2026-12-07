import Foundation

/// claude CLI process existence detection (the coarse reachability signal of Claude liveness).
///
/// Claude holds no transcript handle (unlike Codex's lsof holding detection), so the registry gives the session's pid and this tool
/// says whether that pid is live. `ClaudeReachabilityDetector` owns it for every round consumer; the registry owner
/// runs it once per reconciliation on its own. The executor is injectable for testing; a `pgrep` that gives no answer reads as
/// no process (best-effort, and the growth signal can still judge activity).
public struct ClaudeProcessDetector: Sendable {

    private let pgrepExecutable: URL
    private let runExecutable: ProcessToolRunner.Executor

    public init(
        pgrepExecutable: URL = URL(fileURLWithPath: "/usr/bin/pgrep"),
        runExecutable: @escaping ProcessToolRunner.Executor = { ProcessToolRunner.run($0, $1) }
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
}
