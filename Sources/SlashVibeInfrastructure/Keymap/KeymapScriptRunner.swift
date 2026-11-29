import Foundation

/// Script steps in key actions: AppleScript / JavaScript for Automation go to `/usr/bin/osascript`, and shell goes to `/bin/zsh -c`.
/// Separate subprocess with a time limit, and the process is ended on timeout; standard output and errors are truncated and written to the log, with no dialog.
/// AppleScript that controls other apps has the system request "Automation" permission from the user according to `NSAppleEventsUsageDescription`.
public enum KeymapScriptRunner {
    public enum Language: Sendable {
        case applescript
        case javascript
        case shell
    }

    public enum Outcome: Equatable, Sendable {
        case finished(status: Int32, output: String)
        case timedOut
        case failedToLaunch(String)
    }

    public static let defaultTimeout: Duration = .seconds(10)
    private static let outputLimit = 2_000

    public static func run(_ source: String, language: Language, timeout: Duration = defaultTimeout) async -> Outcome {
        let process = Process()
        switch language {
        case .applescript:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "AppleScript", "-e", source]
        case .javascript:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "JavaScript", "-e", source]
        case .shell:
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", source]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let finished: AsyncStream<Void> = AsyncStream { continuation in
            process.terminationHandler = { _ in continuation.yield(); continuation.finish() }
        }
        do {
            try process.run()
        } catch {
            return .failedToLaunch(error.localizedDescription)
        }
        let timedOut = await withTaskGroup(of: Bool.self) { group in
            group.addTask { for await _ in finished { return false }; return false }
            group.addTask { try? await Task.sleep(for: timeout); return true }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if timedOut, process.isRunning {
            process.terminate()
            return .timedOut
        }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        let output = String(decoding: data.prefix(outputLimit), as: UTF8.self)
        return .finished(status: process.terminationStatus, output: output)
    }
}
