import Foundation

/// Background service process probe: `pgrep -f "opencode serve"` (the TUI and `opencode run` are the same binary,
/// distinguishable only by arguments). pgrep exit code 1 = no match.
public struct OpenCodeServiceDetector: Sendable {
    private let pgrepExecutable: URL
    private let runExecutable: ProcessToolRunner.Executor

    public init(
        pgrepExecutable: URL = URL(fileURLWithPath: "/usr/bin/pgrep"),
        runExecutable: @escaping ProcessToolRunner.Executor = { ProcessToolRunner.run($0, $1) }
    ) {
        self.pgrepExecutable = pgrepExecutable
        self.runExecutable = runExecutable
    }

    /// Whether the service process exists. A `pgrep` that gives no answer reads as not running.
    public func isRunning() -> Bool {
        guard let output = runExecutable(pgrepExecutable, ["-f", "opencode serve"]) else { return false }
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
