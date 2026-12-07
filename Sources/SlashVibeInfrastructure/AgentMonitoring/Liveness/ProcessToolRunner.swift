import Foundation

/// Runs one probe tool and returns its stdout (design/mechanisms.md "Process probes"): `pgrep`, `lsof` or `ps`.
///
/// nil means the tool gave no answer: it could not be started, or it exited with a status other than 0 and 1. Status 1 is "no match"
/// for `pgrep` and `lsof`, so it returns the output like status 0. A nil answer writes one warning with the tool and the reason, and
/// the caller reads the fact as not found.
public enum ProcessToolRunner {

    /// The executor a caller injects in place of a real tool: given the executable and the arguments, it returns stdout or nil.
    public typealias Executor = @Sendable (URL, [String]) -> String?

    public static func run(_ executableURL: URL, _ arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = executableURL
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
        } catch {
            SlashVibeLog.log(
                "probe.tool.failed tool=\(executableURL.path) reason=not started: \(error.localizedDescription)",
                category: .agent,
                level: .warning
            )
            return nil
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 || task.terminationStatus == 1 else {
            SlashVibeLog.log(
                "probe.tool.failed tool=\(executableURL.path) args=\(arguments) reason=exit status \(task.terminationStatus)",
                category: .agent,
                level: .warning
            )
            return nil
        }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
