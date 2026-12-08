import Darwin
import Foundation

/// Runs the packaged hook relay, the helper the agent's hook command starts (`Helpers/agent-hook-bridge` in the app
/// bundle), the way the agent starts it: the hook's stdin goes in, the frame leaves for the socket, and what the relay
/// prints is what the agent reads.
///
/// The relay is started with `posix_spawn` and reaped with `waitpid`, never with `Process.waitUntilExit()`
/// (docs/pitfalls/swift-concurrency-wait-until-exit-hang.md).
enum HookRelayDriver {
    enum Failure: Error, CustomStringConvertible, Sendable {
        case helperMissing(path: String)
        case pipeFailed(code: Int32)
        case spawnFailed(path: String, code: Int32)
        case stdinClosed
        case stdinWriteFailed(code: Int32)
        /// The relay was still running at the end of the timeout and has been killed.
        case didNotExit(pid: pid_t)
        case waitFailed(code: Int32)

        var description: String {
            switch self {
            case .helperMissing(let path): return "the app bundle carries no hook relay at \(path)"
            case .pipeFailed(let code): return "pipe() failed: \(code)"
            case .spawnFailed(let path, let code): return "posix_spawn of \(path) failed: \(code)"
            case .stdinClosed: return "the relay's stdin was handed over already"
            case .stdinWriteFailed(let code): return "writing the relay's stdin failed: \(code)"
            case .didNotExit(let pid): return "hook relay \(pid) did not exit before the timeout; it was killed"
            case .waitFailed(let code): return "waitpid failed: \(code)"
            }
        }
    }

    struct Output: Sendable {
        /// The relay's exit status; negative when a signal ended it.
        let exitStatus: Int32
        let stdout: Data
        let stderr: Data
    }

    /// One running relay process.
    final class Running: @unchecked Sendable {
        let pid: pid_t
        private let stdinFD: Int32
        private let stdoutFD: Int32
        private let stderrFD: Int32
        private var stdinOpen = true

        /// Hands the relay the hook's stdin and closes it. The frame is now on its way to the socket; a relay started
        /// with `blocking` then waits for SlashVibe's reply. A relay that exited before reading is reported as an error
        /// (`stdinWriteFailed` with `EPIPE`); SIGPIPE stays ignored for the write, so the test process survives it.
        func send(_ hookInput: Data) throws {
            guard stdinOpen else { throw Failure.stdinClosed }
            stdinOpen = false
            defer { close(stdinFD) }
            guard !hookInput.isEmpty else { return }
            let previous = signal(SIGPIPE, SIG_IGN)
            defer { signal(SIGPIPE, previous) }
            try hookInput.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(stdinFD, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                    guard written > 0 else { throw Failure.stdinWriteFailed(code: errno) }
                    offset += written
                }
            }
        }

        /// Waits for the relay to exit and returns what it printed for the agent. A relay still running at the end of
        /// `timeout` is killed and reported: a relay that waits forever is a reply that never came.
        func finish(timeout: Duration = .seconds(10)) async throws -> Output {
            let stdout = Task.detached(priority: .utility) { [stdoutFD] in Self.readToEnd(stdoutFD) }
            let stderr = Task.detached(priority: .utility) { [stderrFD] in Self.readToEnd(stderrFD) }
            let status = try await Task.detached(priority: .utility) { [pid] in
                var status: Int32 = 0
                let deadline = ContinuousClock.now.advanced(by: timeout)
                // wait-exempt: reaps the relay with waitpid and kills it at the deadline; the caller judges the exit.
                while true {
                    let reaped = waitpid(pid, &status, WNOHANG)
                    guard reaped >= 0 else { throw Failure.waitFailed(code: errno) }
                    if reaped == pid { return status }
                    guard ContinuousClock.now < deadline else {
                        kill(pid, SIGKILL)
                        _ = waitpid(pid, &status, 0)
                        throw Failure.didNotExit(pid: pid)
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }.value
            return Output(
                exitStatus: Self.exitStatus(of: status),
                stdout: await stdout.value,
                stderr: await stderr.value
            )
        }

        fileprivate init(pid: pid_t, stdinFD: Int32, stdoutFD: Int32, stderrFD: Int32) {
            self.pid = pid
            self.stdinFD = stdinFD
            self.stdoutFD = stdoutFD
            self.stderrFD = stderrFD
        }

        private static func readToEnd(_ fd: Int32) -> Data {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    data.append(buffer, count: count)
                } else if !(count < 0 && errno == EINTR) {
                    close(fd)
                    return data
                }
            }
        }

        /// A normal exit carries its code in the second byte; a signal leaves the low byte set.
        private static func exitStatus(of status: Int32) -> Int32 {
            status & 0x7F == 0 ? (status >> 8) & 0xFF : -(status & 0x7F)
        }
    }

    /// - Parameters:
    ///   - source: the provider name the relay is installed with (`--source`), for example `claude`.
    ///   - socketPath: the transport's socket for that provider.
    ///   - blocking: the relay waits for SlashVibe's reply before it exits, as the installer starts it for an event
    ///     that needs an answer.
    static func start(source: String, socketPath: String, blocking: Bool) throws -> Running {
        let helper = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/Helpers/agent-hook-bridge")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw Failure.helperMissing(path: helper.path)
        }
        var stdinPipe: [Int32] = [0, 0]
        var stdoutPipe: [Int32] = [0, 0]
        var stderrPipe: [Int32] = [0, 0]
        guard pipe(&stdinPipe) == 0, pipe(&stdoutPipe) == 0, pipe(&stderrPipe) == 0 else {
            throw Failure.pipeFailed(code: errno)
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        // The relay reads the stdin pipe's read end and writes the other two pipes' write ends; this process keeps the opposite ends.
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, stdinPipe[1])
        posix_spawn_file_actions_addclose(&actions, stdoutPipe[0])
        posix_spawn_file_actions_addclose(&actions, stderrPipe[0])

        var arguments = [helper.path, "--source", source, "--socket-path", socketPath]
        if blocking { arguments.append("--blocking") }
        let cArguments: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { cArguments.forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, helper.path, &actions, nil, cArguments, environ)
        posix_spawn_file_actions_destroy(&actions)
        // The ends that belong to the relay close here: the relay's exit is then an end of file on its stdout and stderr,
        // and closing the stdin write end in `send` is the relay's end of stdin.
        close(stdinPipe[0])
        close(stdoutPipe[1])
        close(stderrPipe[1])
        guard result == 0 else {
            close(stdinPipe[1])
            close(stdoutPipe[0])
            close(stderrPipe[0])
            throw Failure.spawnFailed(path: helper.path, code: result)
        }
        return Running(pid: pid, stdinFD: stdinPipe[1], stdoutFD: stdoutPipe[0], stderrFD: stderrPipe[0])
    }
}
