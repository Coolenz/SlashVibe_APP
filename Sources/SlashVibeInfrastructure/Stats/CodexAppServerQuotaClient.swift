import Foundation
import SlashVibeDeviceProtocols

/// Read-only quota client for the Codex official app-server.
///
/// This boundary uses the app-server's NDJSON JSON-RPC protocol directly, without going through the desktop
/// `~/.codex/ipc/ipc.sock` Layer A routing. The latter handles only routing between desktop clients
/// and does not guarantee to carry `account/rateLimits/read`. The client keeps one subprocess resident and reuses it, to avoid launching Codex repeatedly
/// per polling cycle; it sends only `initialize` and `account/rateLimits/read`.
public actor CodexAppServerQuotaClient: CodexRateLimitsSource {
    public enum ClientError: Error, Sendable, Equatable {
        case executableUnavailable
        case launchFailed
        case connectionLost
        case timeout
        case serverRejected
        case malformedResponse
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Data, any Error>
        let timeout: Task<Void, Never>
    }

    private let executableURL: URL?
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var waiters: [String: Waiter] = [:]
    private var generation = 0
    private var initialized = false

    public init(executableURL: URL? = nil) {
        self.executableURL = executableURL
    }

    deinit {
        process?.terminate()
    }

    public func readRateLimits() async throws -> Data {
        try await ensureInitialized()
        do {
            return try await request(
                method: "account/rateLimits/read",
                params: NSNull(),
                timeout: .seconds(5)
            )
        } catch {
            shutdown(error: error)
            throw error
        }
    }

    public func deactivate() async {
        shutdown(error: ClientError.connectionLost)
    }

    private func ensureInitialized() async throws {
        if initialized, process?.isRunning == true { return }
        shutdown(error: ClientError.connectionLost)
        try launch()

        do {
            let response = try await request(
                method: "initialize",
                params: [
                    "clientInfo": [
                        "name": "slashvibe",
                        "title": "SlashVibe",
                        "version": "1",
                    ],
                    "capabilities": [:] as [String: Any],
                ] as [String: Any],
                timeout: .seconds(5)
            )
            guard Self.hasResult(response) else { throw ClientError.malformedResponse }
            try send([
                "method": "initialized",
                "params": [:] as [String: Any],
            ])
            initialized = true
        } catch {
            shutdown(error: error)
            throw error
        }
    }

    private func launch() throws {
        // Rediscover on every restart, allowing the CLI path to change after a desktop update.
        guard let executableURL = executableURL ?? Self.defaultExecutableURL(),
              FileManager.default.isExecutableFile(atPath: executableURL.path)
        else { throw ClientError.executableUnavailable }

        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw ClientError.launchFailed
        }

        generation += 1
        let activeGeneration = generation
        self.process = process
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading
        stdoutBuffer.removeAll(keepingCapacity: true)

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { await self?.receiveStdout(data, generation: activeGeneration) }
        }
        // The app-server's stderr is for diagnostics only; keep draining it so the pipe does not fill up and block the subprocess.
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            _ = handle.availableData
        }
    }

    private func request(
        method: String,
        params: Any,
        timeout: Duration
    ) async throws -> Data {
        let requestID = UUID().uuidString
        return try await withCheckedThrowingContinuation { continuation in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.failWaiter(requestID: requestID, error: ClientError.timeout)
            }
            waiters[requestID] = Waiter(continuation: continuation, timeout: timeoutTask)
            do {
                try send([
                    "id": requestID,
                    "method": method,
                    "params": params,
                ])
            } catch {
                failWaiter(requestID: requestID, error: error)
            }
        }
    }

    private func send(_ object: [String: Any]) throws {
        guard let stdinHandle, process?.isRunning == true else {
            throw ClientError.connectionLost
        }
        guard JSONSerialization.isValidJSONObject(object) else {
            throw ClientError.malformedResponse
        }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        do {
            try stdinHandle.write(contentsOf: data)
        } catch {
            throw ClientError.connectionLost
        }
    }

    private func receiveStdout(_ data: Data, generation: Int) {
        guard generation == self.generation else { return }
        guard !data.isEmpty else {
            shutdown(error: ClientError.connectionLost)
            return
        }
        stdoutBuffer.append(data)
        while let newline = stdoutBuffer.firstIndex(of: 0x0A) {
            let line = Data(stdoutBuffer[..<newline])
            stdoutBuffer.removeSubrange(...newline)
            handleLine(line)
        }
    }

    private func handleLine(_ line: Data) {
        guard !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let requestID = object["id"] as? String,
              let waiter = waiters.removeValue(forKey: requestID)
        else { return }
        waiter.timeout.cancel()
        if object["error"] != nil {
            waiter.continuation.resume(throwing: ClientError.serverRejected)
        } else {
            waiter.continuation.resume(returning: line)
        }
    }

    private func failWaiter(requestID: String, error: any Error) {
        guard let waiter = waiters.removeValue(forKey: requestID) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(throwing: error)
    }

    private func shutdown(error: any Error) {
        initialized = false
        generation += 1
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        try? stderrHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        stdoutBuffer.removeAll(keepingCapacity: false)

        if let process, process.isRunning { process.terminate() }
        self.process = nil
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending {
            waiter.timeout.cancel()
            waiter.continuation.resume(throwing: error)
        }
    }

    private static func hasResult(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return object["result"] != nil && object["error"] == nil
    }

    static func defaultExecutableURL(
        isExecutableFile: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        // The candidate list shares the version gate with hook trust (`CodexCLILocator`).
        CodexCLILocator.firstExecutableURL(isExecutableFile: isExecutableFile)
    }
}

public protocol CodexRateLimitsSource: Sendable {
    func readRateLimits() async throws -> Data
    func deactivate() async
}
