import Darwin
import Foundation

// slashvibe-hook-relay: v2 wire forwarder from provider hooks to SlashVibe `HookTransport`.
//
// Each hook trigger makes the provider start a separate relay process. The relay does not parse payload semantics, redact, or
// cache: it only wraps the raw stdin payload + env-allowlisted context + deliveryMode into a v2 wire envelope
// `{payload, context, deliveryMode}` and sends it as one NDJSON line to the SlashVibe Unix socket.
//
// In blocking mode it waits for SlashVibe's writeback wire, translates it by source into the provider hook
// stdout format, writes stdout, and exits 0. In fire-and-forget mode it calls shutdown(SHUT_WR) right after sending and exits 0.
//
// argv: <relay_path> --source <claude|codex|opencode> --socket-path <path> [--blocking]
// The exit code reflects only the relay process's own health; business results (approve/deny) are in the stdout JSON.

private struct RelayArgs {
    let source: RelaySource
    let socketPath: String
    let blocking: Bool
    let statusLine: Bool
    let forwardCommand: String?
}

private func parseRelayArgs(_ args: [String]) -> RelayArgs? {
    func value(for flag: String, trim: Bool = true) -> String? {
        guard let index = args.firstIndex(of: flag),
              args.indices.contains(index + 1) else { return nil }
        let raw = args[index + 1]
        let v = trim ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : raw
        return v.isEmpty ? nil : v
    }
    guard let sourceName = value(for: "--source"),
          let socketPath = value(for: "--socket-path") else { return nil }
    let statusLine = args.contains("--statusline")
    let blocking = args.contains("--blocking")
    guard !statusLine || (sourceName == RelaySource.claude.rawValue && !blocking) else { return nil }
    // A source without a translation can only come from a hand-edited hook configuration. Nothing is sent: the frame would
    // reach no lane, and a blocking hook would wait for a reply that never comes.
    guard let source = RelaySource(rawValue: sourceName) else {
        let known = RelaySource.allCases.map(\.rawValue).joined(separator: ", ")
        die("unknown --source \"\(sourceName)\": this relay translates writebacks for \(known)")
    }
    return RelayArgs(
        source: source, socketPath: socketPath, blocking: blocking,
        statusLine: statusLine, forwardCommand: value(for: "--forward-command", trim: false)
    )
}

private func env(_ key: String) -> String? {
    nonEmpty(ProcessInfo.processInfo.environment[key])
}

// MARK: - context whitelist

/// Collects the v2 wire context. cwd comes from the payload `cwd` (guaranteed by the provider); the rest comes from env.
/// The relay only collects and forwards; it does not redact (redaction is the provider adapter's job).
private func buildContext(payload: [String: Any], capturedAt: Date) -> [String: Any] {
    var context: [String: Any] = [
        "captured_at": capturedAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
        "parent_pid": Int(getppid()),
    ]
    if let bundleID = env("__CFBundleIdentifier") { context["bundle_identifier"] = bundleID }
    if let cwd = nonEmpty(payload["cwd"] as? String) ?? env("PWD") { context["cwd"] = cwd }
    if let termProgram = env("TERM_PROGRAM") { context["term_program"] = termProgram }
    if let termSessionId = env("ITERM_SESSION_ID") ?? env("TERM_SESSION_ID") {
        context["term_session_id"] = termSessionId
    }
    if let tmuxPane = env("TMUX_PANE") ?? env("TMUX") { context["tmux_pane"] = tmuxPane }
    if let tty = resolveTerminalTTY() { context["tty"] = tty }
    return context
}

/// Resolves the terminal tty (needed only for terminal sessions; `TerminalContextAnchor` uses it for
/// exact tab positioning under Apple_Terminal).
///
/// The original `resolveTTY()` degraded to up to 12
/// `/bin/ps` subprocess walks when no `TTY`/`TERM_PROGRAM` env was present (6 parent levels × tty+ppid, Foundation `Process` waiting synchronously),
/// measured at ~350ms per hook trigger. Hooks spawned by GUI apps (e.g. Codex.app) hit exactly this
/// path: no terminal identity, stdin is a pipe, and their jump anchor uses an app deep link
/// (`CodexContextAnchor`'s `codex://threads/<id>`), so `tty` is never consumed.
///
/// Rules: with a terminal identity (`TERM_PROGRAM`/`TERM_SESSION_ID`/`ITERM_SESSION_ID`) keep
/// resolving; with no terminal identity + `__CFBundleIdentifier` (spawned by an app bundle process) skip;
/// any other unknown environment keeps the original behavior.
private func resolveTerminalTTY() -> String? {
    let isTerminalSession = env("TERM_PROGRAM") != nil
        || env("TERM_SESSION_ID") != nil
        || env("ITERM_SESSION_ID") != nil
    if !isTerminalSession, env("__CFBundleIdentifier") != nil {
        return nil
    }
    return resolveTTY()
}

private func resolveTTY() -> String? {
    if let tty = env("TTY") ?? env("GPG_TTY") { return tty }
    if isatty(STDIN_FILENO) != 0, let name = ttyname(STDIN_FILENO) {
        return String(cString: name)
    }
    var pid = getppid()
    for _ in 0..<6 where pid > 0 {
        if let tty = ttyOfProcess(pid) { return tty }
        pid = parentOfProcess(pid)
    }
    return nil
}

private func ttyOfProcess(_ pid: pid_t) -> String? {
    guard let raw = shellOutput("/bin/ps", ["-p", String(pid), "-o", "tty="]) else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != "??", trimmed != "-" else { return nil }
    return trimmed.hasPrefix("/dev/") ? trimmed : "/dev/\(trimmed)"
}

private func parentOfProcess(_ pid: pid_t) -> pid_t {
    guard let raw = shellOutput("/bin/ps", ["-p", String(pid), "-o", "ppid="]) else { return 0 }
    return pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
}

private func shellOutput(_ executablePath: String, _ arguments: [String]) -> String? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executablePath)
    task.arguments = arguments
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = Pipe()
    do { try task.run() } catch { return nil }
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { return nil }
    return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
}

// MARK: - v2 wire envelope

private func buildEnvelope(payload: [String: Any], context: [String: Any], deliveryMode: String) -> Data? {
    let envelope: [String: Any] = [
        "payload": payload,
        "context": context,
        "deliveryMode": deliveryMode,
    ]
    guard JSONSerialization.isValidJSONObject(envelope) else { return nil }
    return try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
}

// MARK: - socket I/O

private func connectSocket(_ socketPath: String, nonBlocking: Bool = false) -> Int32? {
    let sock = socket(AF_UNIX, SOCK_STREAM, 0)
    guard sock >= 0 else { return nil }
    var on: Int32 = 1
    _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    if nonBlocking {
        _ = fcntl(sock, F_SETFL, fcntl(sock, F_GETFL, 0) | O_NONBLOCK)
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = socketPath.utf8CString
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
        close(sock)
        return nil
    }
    _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
        pathBytes.withUnsafeBufferPointer { source in
            memcpy(ptr, source.baseAddress, source.count)
        }
    }
    let connectResult = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connectResult == 0 else {
        close(sock)
        return nil
    }
    return sock
}

private func sendLine(_ data: Data, on sock: Int32) -> Bool {
    var bytes = data
    bytes.append(0x0A)
    return bytes.withUnsafeBytes { buffer in
        guard let base = buffer.baseAddress else { return false }
        return send(sock, base, buffer.count, 0) == buffer.count
    }
}

/// Blocking read of one response line (SlashVibe writeback wire). Polls until a line arrives or the connection closes.
/// Timeout cap is 24h (the provider-side hook timeout kills the process first).
private func readResponseLine(on sock: Int32, timeout: TimeInterval) -> String? {
    let deadline = Date().addingTimeInterval(timeout)
    var buffer = Data()
    while Date() < deadline {
        var pollFD = pollfd(fd: sock, events: Int16(POLLIN), revents: 0)
        let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1_000))
        if poll(&pollFD, 1, min(remainingMs, 500)) <= 0 { continue }

        var chunk = [UInt8](repeating: 0, count: 4_096)
        let bytesRead = recv(sock, &chunk, chunk.count, 0)
        if bytesRead <= 0 { return nil }
        buffer.append(contentsOf: chunk.prefix(bytesRead))
        if let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.prefix(upTo: newlineIndex)
            return String(data: lineData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    return nil
}

// MARK: - exit helpers

private func die(_ message: String) -> Never {
    if let data = "slashvibe-hook-relay: \(message)\n".data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
    exit(1)
}

private func writeStdout(_ data: Data) {
    if data.isEmpty { return }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

// MARK: - main

/// statusLine forwards only session_id / rate_limits, skipping the hook's terminal probing. When the connection is busy or the app
/// is absent, this push is dropped; whether or not it is delivered, the user's original statusLine receives the raw stdin.
private func relayStatusLine(_ raw: Data, args: RelayArgs) {
    if let input = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
       let sessionID = input["session_id"] as? String, !sessionID.isEmpty {
        var payload: [String: Any] = ["session_id": sessionID]
        payload["rate_limits"] = input["rate_limits"]
        let context: [String: Any] = [
            "captured_at": Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
        ]
        if let envelope = buildEnvelope(payload: payload, context: context, deliveryMode: "fireAndForget"),
           let sock = connectSocket(args.socketPath, nonBlocking: true) {
            _ = sendLine(envelope, on: sock)
            _ = shutdown(sock, Int32(SHUT_WR))
            close(sock)
        }
    }

    guard let command = args.forwardCommand else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", command]
    let input = Pipe()
    process.standardInput = input
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    do {
        try process.run()
        try? input.fileHandleForWriting.write(contentsOf: raw)
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        exit(process.terminationStatus)
    } catch {
        die("failed to run original statusLine")
    }
}

@main
struct SlashVibeHookRelay {
    static func main() {
        signal(SIGPIPE, SIG_IGN)

        let arguments = CommandLine.arguments
        guard let args = parseRelayArgs(arguments) else {
            die("argv parse failed: expected --source <claude|codex|opencode> --socket-path <path> [--blocking]")
        }

        let raw = FileHandle.standardInput.readDataToEndOfFile()
        if args.statusLine {
            relayStatusLine(raw, args: args)
            return
        }
        guard !raw.isEmpty,
              let payload = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            die("stdin is not a JSON object")
        }

        let context = buildContext(payload: payload, capturedAt: Date())
        let deliveryMode = args.blocking ? "blocking" : "fireAndForget"
        guard let envelopeData = buildEnvelope(payload: payload, context: context, deliveryMode: deliveryMode) else {
            die("failed to build v2 wire envelope")
        }

        // SlashVibe not running → connect refused → exit 0, no stdout → provider takes its default behavior.
        guard let sock = connectSocket(args.socketPath) else { exit(0) }
        defer { close(sock) }

        guard sendLine(envelopeData, on: sock) else {
            die("failed to send envelope to socket")
        }

        // fire-and-forget: half-close the write end right after sending, then exit. `HookTransport` treats connection EOF as disconnect.
        if !args.blocking {
            _ = shutdown(sock, Int32(SHUT_WR))
            exit(0)
        }

        // blocking: wait for SlashVibe's writeback wire and translate it to provider stdout.
        guard let responseLine = readResponseLine(on: sock, timeout: 24 * 60 * 60) else {
            // No response (connection closed/timeout) → no stdout → provider default behavior. The relay itself has no bug → exit 0.
            exit(0)
        }
        guard let translated = RelayResponseSerializer.translate(
            source: args.source,
            wire: responseLine,
            originalPayload: payload
        ) else {
            // Malformed JSON from SlashVibe → a SlashVibe bug, not a relay bug → exit 0 + stderr.
            FileHandle.standardError.write("slashvibe-hook-relay: malformed writeback wire\n".data(using: .utf8)!)
            exit(0)
        }
        writeStdout(translated)
        exit(0)
    }
}
