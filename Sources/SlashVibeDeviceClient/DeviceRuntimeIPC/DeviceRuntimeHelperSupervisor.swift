import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Host supervision of the device runtime helper: spawn `slashvibe-device-runtime --socket-path <random 0600>`,
/// restart with backoff on unexpected exit (0.5 s start, 10 s cap, reset to zero after a successful handshake), and reconnect with a new socket path
/// and `runtime.start` replay (ADR 0009 "Lifecycle is bound to the host; no resident service"). The helper lifecycle is bound only to the host: an explicit stop
/// terminates the process and stops restarting; when the host crashes the helper exits on its own after the IPC disconnects (`onSessionEnd`).
/// A missing helper or a failed start is not fatal: the device surface stays disconnected (equivalent to no device plugged in), and the rest of the main process is unaffected.
public actor DeviceRuntimeHelperSupervisor {
    public struct Configuration: Sendable, Equatable {
        /// When nil uses the bundled default location: `Bundle.main/Contents/Resources/Helpers/slashvibe-device-runtime`.
        public var helperExecutableURL: URL?
        public var restartBackoffSeconds: [TimeInterval] = [0.5, 1, 2, 4, 8, 10]
        public var attachTimeoutSeconds: TimeInterval = 5
        public var attachRetryInterval: TimeInterval = 0.05
        public var clientName: String = "slashvibe-mac"

        public init(
            helperExecutableURL: URL? = nil,
            restartBackoffSeconds: [TimeInterval] = [0.5, 1, 2, 4, 8, 10],
            attachTimeoutSeconds: TimeInterval = 5,
            attachRetryInterval: TimeInterval = 0.05,
            clientName: String = "slashvibe-mac"
        ) {
            self.helperExecutableURL = helperExecutableURL
            self.restartBackoffSeconds = restartBackoffSeconds
            self.attachTimeoutSeconds = attachTimeoutSeconds
            self.attachRetryInterval = attachRetryInterval
            self.clientName = clientName
        }
    }

    public enum SupervisorError: Error, Equatable {
        case helperMissing(URL)
        case attachTimedOut(String)
    }

    static let helperName = "slashvibe-device-runtime"

    /// Upper limit of a single stderr forward: only a fallback for runaway output; a start failure or fatal runtime error has only a line or two.
    private static let maximumStderrChunkBytes = 4096

    private let client: DeviceRuntimeIPCClient
    private let configuration: Configuration
    private let fileManager: FileManager
    /// Lifecycle log outlet: the assembly root and the IPC connection hook up the same closure, so the whole course of one restart lands in the same filter.
    private let log: @Sendable (String, LogLevel) -> Void

    private var intended = false
    private var backoffIndex = 0
    /// The how-many-th launch of the helper within this process (incremented on each launch, never reset); failure lines mark which launch had the problem.
    private var attempt = 0
    private var currentProcess: Process?
    private var currentSocketDirectory: URL?
    /// Restart generation: when an old delayed task wakes and a newer generation already exists it steps down directly, without piling up.
    private var restartGeneration = 0
    /// Count of consecutive launch failures; reset to zero once it comes up.
    private var consecutiveFailures = 0
    /// Health change: consecutive failures reaching `unhealthyAfterFailures` report (false, reason), and coming up afterwards reports (true, nil).
    private var healthHandler: (@Sendable (_ healthy: Bool, _ reason: String?) -> Void)?
    private static let unhealthyAfterFailures = 3

    /// Tell the user when the device service never comes up (error floating window); connected by the composition root after the UI is ready.
    public func setHealthHandler(_ handler: @escaping @Sendable (_ healthy: Bool, _ reason: String?) -> Void) {
        healthHandler = handler
    }

    public init(
        client: DeviceRuntimeIPCClient,
        configuration: Configuration = Configuration(),
        fileManager: FileManager = .default,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.client = client
        self.configuration = configuration
        self.fileManager = fileManager
        self.log = log
    }

    public func start() async {
        guard !intended else { return }
        intended = true
        await launchAttempt()
    }

    /// Explicit stop (linked to host exit): terminate the helper, cancel pending restarts, clean up the socket directory.
    /// Close the session first, then terminate the process: the helper exits only after the session is marked ended, so the connection side does not leave a disconnect log
    /// shaped like a crash; the helper also finishes its own teardown treating the host disconnect as a normal exit path.
    public func stop() async {
        intended = false
        restartGeneration += 1
        let pid = currentProcess?.processIdentifier
        await client.shutdown()
        terminateCurrentProcess()
        cleanupSocketDirectory()
        if let pid {
            log("deviceRuntime.helper stopped pid=\(pid)", .info)
        }
    }

    /// pid of the current helper process (nil when not running); an observation surface, for tests and diagnostics only.
    public func currentHelperProcessIdentifier() -> Int32? {
        currentProcess?.processIdentifier
    }

    // MARK: - Start / restart

    private func launchAttempt() async {
        guard intended else { return }
        restartGeneration += 1
        attempt += 1
        // The launch sequence number and this process are fixed at the entry point: while attach waits, later launches may interleave on the actor,
        // and a log reading the state at that time would be attributed to a different launch.
        let attemptNumber = attempt
        let helperURL = configuration.helperExecutableURL ?? packagedHelperURL()
        var spawnedProcess: Process?
        do {
            guard fileManager.isExecutableFile(atPath: helperURL.path) else {
                throw SupervisorError.helperMissing(helperURL)
            }
            let socketDirectory = try makeSocketDirectory()
            let socketPath = socketDirectory.appendingPathComponent("runtime.sock").path
            let process = try spawnHelper(at: helperURL, socketPath: socketPath, attempt: attemptNumber)
            spawnedProcess = process
            currentProcess = process
            currentSocketDirectory = socketDirectory
            try await attachUntilReady(socketPath: socketPath)
            backoffIndex = 0
            if consecutiveFailures >= Self.unhealthyAfterFailures {
                healthHandler?(true, nil)
            }
            consecutiveFailures = 0
            log(
                "deviceRuntime.helper started pid=\(process.processIdentifier) attempt=#\(attemptNumber)",
                .notice)
        } catch {
            let reason = String(describing: error)
            consecutiveFailures += 1
            if consecutiveFailures == Self.unhealthyAfterFailures {
                healthHandler?(false, reason)
            }
            terminateCurrentProcess()
            cleanupSocketDirectory()
            let delay = scheduleRestart()
            log(
                "deviceRuntime.helper launch failed pid=\(Self.describe(spawnedProcess?.processIdentifier)) attempt=#\(attemptNumber) reason=\(reason) next_in_ms=\(Self.milliseconds(delay))",
                .error)
        }
    }

    /// pid and attempt come from the exit callback, i.e. the exiting process's own identity.
    private func handleUnexpectedTermination(
        attempt attemptNumber: Int, pid: Int32, status: Int32, reason: Process.TerminationReason
    ) {
        guard intended else { return }
        currentProcess = nil
        cleanupSocketDirectory()
        let delay = scheduleRestart()
        log(
            "deviceRuntime.helper exited unexpectedly pid=\(pid) exit=\(Self.describeExit(status: status, reason: reason)) attempt=#\(attemptNumber) next_in_ms=\(Self.milliseconds(delay))",
            .error)
    }

    /// Schedule the next launch, returning the backoff duration for this time.
    private func scheduleRestart() -> TimeInterval {
        let backoff = configuration.restartBackoffSeconds
        let delay = backoff[min(backoffIndex, max(backoff.count - 1, 0))]
        backoffIndex = min(backoffIndex + 1, max(backoff.count - 1, 0))
        // Do not cancel the in-flight task: scheduleRestart may have been initiated by the current attempt itself,
        // and self-cancellation would interrupt the next attempt's backoff sleep into a CancellationError storm;
        // converge instead by generation + intended, and the old task steps down when it wakes.
        restartGeneration += 1
        let generation = restartGeneration
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, await self.isLiveRestart(generation) else { return }
            await self.launchAttempt()
        }
        return delay
    }

    private func isLiveRestart(_ generation: Int) -> Bool {
        intended && generation == restartGeneration
    }

    private static func describe(_ pid: Int32?) -> String {
        pid.map(String.init) ?? "none"
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        Int((seconds * 1000).rounded())
    }

    /// Exit form: killed by a signal carries the signal number and name; exiting on its own carries the exit code.
    private static func describeExit(status: Int32, reason: Process.TerminationReason) -> String {
        switch reason {
        case .uncaughtSignal:
            let name = String(cString: strsignal(status))
            return "signal(\(status)) \"\(name)\""
        case .exit:
            return "code(\(status))"
        @unknown default:
            return "status(\(status))"
        }
    }

    // MARK: - Process and socket directory

    private func spawnHelper(at url: URL, socketPath: String, attempt attemptNumber: Int) throws -> Process {
        let process = Process()
        process.executableURL = url
        process.arguments = ["--socket-path", socketPath]
        let stderr = Pipe()
        process.standardError = stderr
        let supervisor = self
        // The exit callback must be installed before run: the process may exit before the next statement after run returns,
        // and a callback installed afterwards is not called retroactively, so the exit evidence is lost.
        process.terminationHandler = { terminated in
            // terminationHandler calls back on an arbitrary queue: carry only Sendable values into the actor.
            let status = terminated.terminationStatus
            let reason = terminated.terminationReason
            let pid = terminated.processIdentifier
            Task {
                await supervisor.handleUnexpectedTermination(
                    attempt: attemptNumber, pid: pid, status: status, reason: reason)
            }
        }
        try process.run()
        forwardStderr(stderr.fileHandleForReading, pid: process.processIdentifier)
        return process
    }

    /// Forward the helper's stderr into the unified log: start failures and fatal runtime errors are written only to stderr, and a release build launched from
    /// Finder inherits a stderr nobody can read. Take notice rather than error — stderr also carries
    /// by-design fallback notes (such as the CLI socket being held by another process of the same user), and process-level faults are logged by the exit line as
    /// error. readabilityHandler calls back on a libdispatch queue; after EOF Foundation keeps
    /// firing the callback, so the handler must be removed synchronously on the callback thread.
    private func forwardStderr(_ handle: FileHandle, pid: Int32) {
        let log = log
        handle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                try? handle.close()
                return
            }
            var text = String(decoding: data.prefix(Self.maximumStderrChunkBytes), as: UTF8.self)
            if data.count > Self.maximumStderrChunkBytes {
                text += "…"
            }
            log(
                "deviceRuntime.helper stderr pid=\(pid) \(text.trimmingCharacters(in: .newlines))",
                .notice)
        }
    }

    private func attachUntilReady(socketPath: String) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(configuration.attachTimeoutSeconds))
        while true {
            do {
                try await client.connect(socketPath: socketPath, client: configuration.clientName)
                return
            } catch {
                guard clock.now < deadline else {
                    throw SupervisorError.attachTimedOut(socketPath)
                }
                try await Task.sleep(for: .seconds(configuration.attachRetryInterval))
            }
        }
    }

    /// sun_path is limited to 104 bytes (including NUL): the `temporaryDirectory` (/var/folders/…/T/)
    /// prefix is about 48 bytes, and the random suffix takes 12 hex digits — a full-length UUID would exceed the limit. The temp tree itself is isolated
    /// per user, and the random name is only to avoid name collisions between concurrent instances of the same user.
    private func makeSocketDirectory() throws -> URL {
        let randomSuffix = UUID().uuidString.filter { $0 != "-" }.prefix(12)
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("sv-drtr-\(randomSuffix)", isDirectory: true)
        precondition(
            directory.path.utf8.count <= 103,
            "runtime socket path exceeds sun_path limit: \(directory.path)")
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    private func packagedHelperURL() -> URL {
        if let url = Bundle.main.url(forResource: Self.helperName, withExtension: nil, subdirectory: "Helpers") {
            return url
        }
        if let resources = Bundle.main.resourceURL {
            return resources.appendingPathComponent("Helpers").appendingPathComponent(Self.helperName)
        }
        return Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/Helpers/\(Self.helperName)", isDirectory: false)
    }

    private func terminateCurrentProcess() {
        guard let process = currentProcess, process.isRunning else {
            currentProcess = nil
            return
        }
        process.terminate()
        currentProcess = nil
    }

    private func cleanupSocketDirectory() {
        guard let directory = currentSocketDirectory else { return }
        currentSocketDirectory = nil
        try? fileManager.removeItem(at: directory)
    }
}
