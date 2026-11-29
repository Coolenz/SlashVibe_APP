import Darwin
import Foundation
import SlashVibeDomain

/// One dictation = one adapter process: JSON Lines are written to stdin (start / audio / context / pause / finish / cancel),
/// and JSON Lines are read from stdout (ready / partial / final / done / error).
/// For the contract see docs/modules/VoiceInput/speech-adapter-protocol-v1.md.
///
/// `final` is accumulated here and joined according to `SpeechPluginText` rules, and when `done` is received it emits once
/// `final → utteranceEnded → closed`: when the runner joins multiple `final`s it always adds a space, which would insert spaces into Chinese.
///
/// Failure semantics: no automatic retry; on an error it sends a fatal `error` and ends the process -- when it happens during recording the dictation flow only records the failure,
/// recording continues as usual and is saved in full, and can be retried from the record.
actor SpeechPluginSessionClient: SpeechSessionClient {
    struct Timeouts: Sendable {
        /// How long after launch it must reply `ready`.
        var ready: Duration
        /// How long after sending `finish` it must reply `done`.
        var done: Duration
        /// The wait between each stage (close stdin → SIGTERM → SIGKILL) when ending the process.
        var terminationGrace: Duration

        static let production = Timeouts(ready: .seconds(10), done: .seconds(120), terminationGrace: .seconds(2))
    }

    struct Configuration: Sendable {
        let command: DevicePluginLaunchCommand
        /// Merged into the inherited environment (including `SLASHVIBE_API_KEY`); values do not go into logs.
        let environment: [String: String]
        let model: String?
        let endpoint: String?
        let sampleRate: Int
        /// ISO-639-1 primary language; nil = auto-detect.
        let language: String?
        let hotWords: [String]
        let contextPlanned: Bool
        let timeouts: Timeouts
        /// Diagnostics on failure (error summary + tail of stderr), written to the plugin's own log panel.
        let diagnostics: @Sendable (String) -> Void
    }

    /// Protocol major version, told to the adapter through `start.version` and `SLASHVIBE_ADAPTER_PROTOCOL`.
    static let protocolVersion = 1
    /// Number of trailing stderr bytes that go into the log: enough to see the error, without flooding the log with model progress output.
    static let stderrLogBytes = 600
    /// Maximum seconds of audio the write side may back up: when the adapter reads slower than real time and the backlog keeps growing it is judged a failure, so memory does not grow without bound.
    static let maxBacklogSeconds = 10

    nonisolated let events: AsyncStream<SpeechEvent>
    private let continuation: AsyncStream<SpeechEvent>.Continuation

    private let configuration: Configuration
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let stderrTail = StderrTail(limit: SpeechPluginSessionClient.stderrLogBytes)
    private var writer: AdapterInputWriter?

    private var segmenter: SpeechPauseSegmenter
    private let packetBytes: Int
    private var pendingAudio = Data()
    private var texts: [String] = []
    private var partialCount = 0
    private var contextSent = false
    private var ready = false
    private var finishSent = false
    private var finished = false
    private var timers: [Task<Void, Never>] = []
    private let launchedAt = ContinuousClock.now

    init(configuration: Configuration) {
        (events, continuation) = AsyncStream.makeStream(of: SpeechEvent.self)
        self.configuration = configuration
        segmenter = SpeechPauseSegmenter(sampleRate: configuration.sampleRate)
        // About 100 ms per packet: when sending capture chunk by chunk (5 ms per chunk from the device mic), the per-line encoding and read/write overhead accumulates.
        packetBytes = max(2, configuration.sampleRate / 10 * 2)
    }

    /// Starts the process and sends `start`. Does not wait for `ready`: recording starts immediately after the key press, and `ready` is guarded by an internal timeout.
    func launch() throws(SpeechSessionStartError) {
        process.executableURL = configuration.command.executableURL
        process.arguments = configuration.command.arguments
        var environment = ProcessInfo.processInfo.environment.merging(configuration.environment) { _, injected in injected }
        environment["SLASHVIBE_ADAPTER_PROTOCOL"] = String(Self.protocolVersion)
        process.environment = environment
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // Writing to stdin after the adapter has exited early triggers SIGPIPE, and the default disposition would kill the whole App; changed so the write reports EPIPE.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let exitStatus = ExitStatusBox()
        process.terminationHandler = { finished in
            exitStatus.set(finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            throw SpeechSessionStartError.server(code: SpeechPluginErrorCode.commandUnavailable, message: "launch: \(error)")
        }
        SlashVibeLog.log("speech adapter launched pid=\(process.processIdentifier) path=\(configuration.command.executableURL.path) arguments=\(configuration.command.arguments)", category: .voice)

        let backlogLimit = configuration.sampleRate * 2 * Self.maxBacklogSeconds * 4 / 3
        writer = AdapterInputWriter(
            handle: stdinPipe.fileHandleForWriting,
            backlogLimit: backlogLimit,
            onFailure: { [weak self] detail in
                Task { await self?.fail(code: SpeechPluginErrorCode.commandFailed, detail: "stdin: \(detail)") }
            }
        )

        let stdout = stdoutPipe.fileHandleForReading
        Task.detached { [weak self] in
            do {
                for try await line in stdout.bytes.lines {
                    await self?.handle(line: line)
                }
            } catch {
                await self?.fail(code: SpeechPluginErrorCode.commandFailed, detail: "stdout: \(error)")
                return
            }
            await self?.outputEnded(exitStatus: exitStatus)
        }
        let stderr = stderrPipe.fileHandleForReading
        let tail = stderrTail
        Task.detached {
            // Both outputs must be drained in parallel: model-type adapters print a lot of progress to stderr, and a full pipe buffer would hang the child process.
            while true {
                let chunk = stderr.availableData
                if chunk.isEmpty { return }
                tail.append(chunk)
            }
        }

        let language: Any = configuration.language ?? NSNull()
        write([
            "type": "start",
            "version": Self.protocolVersion,
            "sampleRate": configuration.sampleRate,
            "encoding": "pcm_s16le",
            "channels": 1,
            "language": language,
            "hotwords": configuration.hotWords,
            "model": configuration.model ?? "",
            "endpoint": configuration.endpoint.map { $0 as Any } ?? NSNull(),
            "contextPlanned": configuration.contextPlanned,
        ])
        startTimer(after: configuration.timeouts.ready) { client in
            await client.readyDeadlinePassed()
        }
    }

    func send(pcm: Data) async throws {
        guard !finished, !finishSent else { return }
        pendingAudio.append(pcm)
        let cuts = segmenter.append(pcm)
        while pendingAudio.count >= packetBytes {
            writeAudio(Data(pendingAudio.prefix(packetBytes)))
            pendingAudio.removeFirst(packetBytes)
        }
        if cuts > 0 {
            // All audio before the cut point is written out first, so `pause` lands at the correct position.
            flushAudio()
            for _ in 0..<cuts { write(["type": "pause"]) }
        }
    }

    func finalize() async throws {
        guard !finished, !finishSent else { return }
        flushAudio()
        finishSent = true
        write(["type": "finish"])
        startTimer(after: configuration.timeouts.done) { client in
            await client.doneDeadlinePassed()
        }
    }

    /// Adapter mode has no polish, so nobody consumes the scene snapshot.
    func replaceSceneContext(with context: SceneContextPayload) async throws {}

    func sendASRContext(lines: [String]) async throws {
        guard !finished, !contextSent, configuration.contextPlanned else { return }
        contextSent = true
        write(["type": "context", "lines": lines])
    }

    func close() async {
        defer { continuation.finish() }
        guard !finished else { return }
        finished = true
        write(["type": "cancel"])
        shutdown()
    }

    func serverSessionID() async -> String? { nil }

    // MARK: - Stdout

    private func handle(line: String) {
        guard !finished else { return }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
              let type = object["type"] as? String
        else {
            fail(code: SpeechPluginErrorCode.commandFailed, detail: "stdout line is not a protocol message (\(trimmed.utf8.count) bytes)")
            return
        }
        switch type {
        case "ready":
            guard !ready else { return }
            ready = true
            SlashVibeLog.log("speech adapter ready afterMs=\(Self.milliseconds(launchedAt.duration(to: .now)))", category: .voice, level: .debug)
        case "partial":
            partialCount += 1
        case "final":
            guard let text = object["text"] as? String else {
                fail(code: SpeechPluginErrorCode.commandFailed, detail: "final without text")
                return
            }
            texts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case "done":
            guard finishSent else {
                fail(code: SpeechPluginErrorCode.commandFailed, detail: "done before finish")
                return
            }
            deliver()
        case "error":
            let code = object["code"] as? String ?? ""
            let message = object["message"] as? String ?? ""
            fail(code: Self.errorCode(for: code), detail: "adapter error code=\(code) message=\(message)")
        default:
            // Protocol v1 allows new message types; unrecognized ones are ignored.
            break
        }
    }

    private func outputEnded(exitStatus: ExitStatusBox) {
        guard !finished else { return }
        let status = exitStatus.value.map { "exit \($0)" } ?? "stdout closed"
        fail(code: SpeechPluginErrorCode.commandFailed, detail: "\(status) before done")
    }

    /// `error.code` in section 4 of the protocol → App error code; unrecognized ones are treated as a generic failure.
    static func errorCode(for adapterCode: String) -> String {
        switch adapterCode {
        case "unauthorized": SpeechPluginErrorCode.unauthorized
        case "quota": SpeechPluginErrorCode.quotaExceeded
        case "unreachable": SpeechPluginErrorCode.unreachable
        case "network": SpeechPluginErrorCode.networkUnavailable
        case "not-configured": SpeechPluginErrorCode.notConfigured
        default: SpeechPluginErrorCode.commandFailed
        }
    }

    // MARK: - Wrap-up

    private func readyDeadlinePassed() {
        guard !ready else { return }
        fail(code: SpeechPluginErrorCode.unreachable, detail: "no ready within \(configuration.timeouts.ready)")
    }

    private func doneDeadlinePassed() {
        fail(code: SpeechPluginErrorCode.commandFailed, detail: "no done within \(configuration.timeouts.done) after finish")
    }

    private func deliver() {
        guard !finished else { return }
        finished = true
        let text = SpeechPluginText.joined(texts)
        SlashVibeLog.log(
            "speech adapter done finals=\(texts.count) partials=\(partialCount) chars=\(text.count) totalMs=\(Self.milliseconds(launchedAt.duration(to: .now)))",
            category: .voice
        )
        if !text.isEmpty {
            continuation.yield(.final(text: text, secondPass: nil))
        }
        continuation.yield(.utteranceEnded)
        continuation.yield(.closed)
        continuation.finish()
        shutdown()
    }

    private func fail(code: String, detail: String) {
        guard !finished else { return }
        finished = true
        SlashVibeLog.log(
            "speech adapter failed code=\(code) detail=\(detail) path=\(configuration.command.executableURL.path) stderr=\(stderrTail.text)",
            category: .voice, level: .error
        )
        configuration.diagnostics("dictation failed code=\(code) detail=\(detail)\nstderr tail: \(stderrTail.text)")
        continuation.yield(.error(code: code, message: detail, fatal: true))
        shutdown()
    }

    /// Closes stdin, and if the adapter does not exit by itself, escalates through SIGTERM and SIGKILL.
    private func shutdown() {
        for timer in timers { timer.cancel() }
        timers.removeAll()
        writer?.close()
        let process = process
        let grace = configuration.timeouts.terminationGrace
        Task.detached {
            try? await Task.sleep(for: grace)
            guard process.isRunning else { return }
            process.terminate()
            try? await Task.sleep(for: grace)
            guard process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }

    // MARK: - Stdin

    private func flushAudio() {
        guard !pendingAudio.isEmpty else { return }
        writeAudio(pendingAudio)
        pendingAudio = Data()
    }

    private func writeAudio(_ pcm: Data) {
        write(["type": "audio", "data": pcm.base64EncodedString()])
    }

    private func write(_ message: [String: Any]) {
        guard let writer else { return }
        guard var line = try? JSONSerialization.data(withJSONObject: message) else {
            preconditionFailure("adapter message is not JSON-serializable: \(message["type"] ?? "?")")
        }
        line.append(0x0A)
        if !writer.write(line), !finished {
            fail(code: SpeechPluginErrorCode.commandFailed, detail: "adapter reads stdin slower than real time (backlog > \(Self.maxBacklogSeconds)s)")
        }
    }

    private func startTimer(after delay: Duration, _ body: @escaping @Sendable (SpeechPluginSessionClient) async -> Void) {
        timers.append(Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await body(self)
        })
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000
    }
}

/// Writes stdin serially. The write is a blocking call, placed on its own queue so it does not block the audio pump.
private final class AdapterInputWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let backlogLimit: Int
    private let onFailure: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "com.slashvibe.speech-adapter.stdin")
    private let lock = NSLock()
    private var queuedBytes = 0
    private var closed = false

    init(handle: FileHandle, backlogLimit: Int, onFailure: @escaping @Sendable (String) -> Void) {
        self.handle = handle
        self.backlogLimit = backlogLimit
        self.onFailure = onFailure
    }

    /// false = the backlog exceeded the limit, and this line was not written.
    func write(_ data: Data) -> Bool {
        lock.lock()
        if closed {
            lock.unlock()
            return true
        }
        guard queuedBytes + data.count <= backlogLimit else {
            lock.unlock()
            return false
        }
        queuedBytes += data.count
        lock.unlock()
        queue.async { [self] in
            do {
                try handle.write(contentsOf: data)
            } catch {
                if !isClosed { onFailure("\(error)") }
            }
            lock.lock()
            queuedBytes -= data.count
            lock.unlock()
        }
        return true
    }

    /// Closes after the queued lines are written, and the adapter reads EOF.
    func close() {
        lock.lock()
        let wasClosed = closed
        closed = true
        lock.unlock()
        guard !wasClosed else { return }
        queue.async { [handle] in try? handle.close() }
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
}

private final class StderrTail: @unchecked Sendable {
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        if data.count > limit { data = Data(data.suffix(limit)) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

private final class ExitStatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?

    func set(_ value: Int32) {
        lock.lock()
        status = value
        lock.unlock()
    }

    var value: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return status
    }
}

enum SpeechPluginText {
    /// Joins two recognition results: when both sides are ASCII characters (English and other scripts that separate words with spaces), one space is added,
    /// while Chinese, Japanese and other scripts that do not separate words with spaces are joined directly.
    static func join(_ lhs: String, _ rhs: String) -> String {
        guard !lhs.isEmpty else { return rhs }
        guard !rhs.isEmpty else { return lhs }
        guard let last = lhs.unicodeScalars.last, let first = rhs.unicodeScalars.first,
              last.isASCII, first.isASCII
        else { return lhs + rhs }
        return lhs + " " + rhs
    }

    static func joined(_ parts: [String]) -> String {
        parts.reduce("") { join($0, $1) }
    }

    /// The setting stores codes like `zh` / `zh-CN` / `en_US`; the protocol passes the ISO-639-1 two-letter primary language.
    static func isoLanguage(_ language: String?) -> String? {
        guard let language, !language.isEmpty else { return nil }
        let primary = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? language
        return primary.lowercased()
    }
}
