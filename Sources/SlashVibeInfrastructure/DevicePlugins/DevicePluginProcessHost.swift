import Darwin
import Foundation
import SlashVibeDomain

/// Plugin process hosting: launch merges injected variables on top of the parent environment (the plugin's own runtime-dependency
/// PATH etc. are inherited from here, ADR 0007 decision 4 -- the host does not host the runtime); the working directory is fixed to
/// the plugin install directory. Exit events carry only pluginID, pid and status code, output events carry only whole lines of text,
/// and Process and FileHandle objects do not leave the actor. This type is unaware of restarts and does not count stop timeouts --
/// the source of truth for policy is in process management.
public actor DevicePluginProcessHost: DevicePluginProcessHostPort {
    /// A partial line without a newline exceeding this byte count is force-split: prevents binary output from inflating the line-splitting buffer without bound
    /// (the split point may fall in the middle of a UTF-8 character, and decoding tolerates it with a replacement character).
    private static let maxPendingLineBytes = 8192

    private let fileManager: FileManager
    private var processes: [String: Process] = [:]
    private let exitContinuation: AsyncStream<DevicePluginExitEvent>.Continuation
    public let exitEvents: AsyncStream<DevicePluginExitEvent>
    private let outputContinuation: AsyncStream<DevicePluginOutputEvent>.Continuation
    public let outputEvents: AsyncStream<DevicePluginOutputEvent>
    /// Output generations advance per plugin: a new launch immediately invalidates the in-flight data of the old process -- under a restart race, the late output of the old
    /// process does not mix into the new process's log (at the cost that residual partial lines of the old process may be lost on a quick restart).
    private var outputGenerations: [String: Int] = [:]
    /// Line-splitting buffer per (plugin, stream): temporary storage for partial lines across read calls.
    private var pendingLines: [String: [DevicePluginOutputStream: [UInt8]]] = [:]

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        (exitEvents, exitContinuation) = AsyncStream.makeStream(of: DevicePluginExitEvent.self)
        (outputEvents, outputContinuation) = AsyncStream.makeStream(of: DevicePluginOutputEvent.self)
    }

    public func launch(
        plugin: DiscoveredDevicePlugin,
        command: DevicePluginLaunchCommand,
        environment: [String: String]
    ) throws(DevicePluginProcessError) -> Int32 {
        // Single flight: when the previous process with the same id has not confirmed exit (its table entry has not been removed by the exit event), it is not launched again,
        // turning "replace without waiting for exit" into an explicit failure instead of two processes coexisting.
        guard processes[plugin.manifest.id] == nil else {
            throw .launchFailed("plugin \(plugin.manifest.id) still has an unfinished process")
        }
        let entryURL = plugin.directory.appendingPathComponent(plugin.manifest.entry, isDirectory: false)
        if command.arguments.isEmpty {
            guard fileManager.isExecutableFile(atPath: entryURL.path) else {
                throw .entryNotFound(entryURL.path)
            }
        } else {
            // Engine mode: the entry is read by the interpreter, so existing is enough; the executable bit is not required.
            guard fileManager.fileExists(atPath: entryURL.path) else {
                throw .entryNotFound(entryURL.path)
            }
        }
        let process = Process()
        process.executableURL = command.executableURL
        process.arguments = command.arguments
        process.currentDirectoryURL = plugin.directory
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, injected in injected }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        let pluginID = plugin.manifest.id
        // The callback must be installed before run(): the process may exit before run() returns,
        // and installing it afterwards does not retroactively call it, so the exit evidence would be lost (same mechanics as spawnHelper
        // in DeviceRuntimeHelperSupervisor). The pid is taken from the process the callback received -- on launch failure
        // process.processIdentifier is not trustworthy.
        process.terminationHandler = { [weak self] terminated in
            // terminationHandler is called back on an arbitrary queue: carry only Sendable values into the actor.
            let pid = terminated.processIdentifier
            let status = terminated.terminationStatus
            Task { await self?.forwardExit(pluginID: pluginID, pid: pid, status: status) }
        }
        do {
            try process.run()
        } catch {
            throw .launchFailed(String(describing: error))
        }
        processes[pluginID] = process
        outputGenerations[pluginID, default: 0] += 1
        let generation = outputGenerations[pluginID] ?? 0
        // The new process's line-splitting buffer starts from zero; residual partial lines of the old process are invalidated by generation and not continued.
        pendingLines[pluginID] = [:]
        installReader(
            stdoutPipe.fileHandleForReading,
            stream: .standardOutput,
            pluginID: pluginID,
            generation: generation)
        installReader(
            stderrPipe.fileHandleForReading,
            stream: .standardError,
            pluginID: pluginID,
            generation: generation)
        return process.processIdentifier
    }

    public func terminate(pluginID: String) {
        // The table entry is kept until the exit event arrives: the host still needs to be able to find it before the plugin exits (after a stop timeout
        // it escalates to SIGKILL, and a full stop on host exit also waits through this path). In the race where the process is already dead,
        // isRunning is false, the exit event still arrives as usual and removes the table entry.
        guard let process = processes[pluginID], process.isRunning else { return }
        process.terminate()
    }

    public func forceTerminate(pluginID: String) {
        // Process has no force-kill interface: SIGKILL is sent directly to the pid, and the table entry is likewise left for the exit event to remove.
        guard let process = processes[pluginID], process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
    }

    private func forwardExit(pluginID: String, pid: Int32, status: Int32) {
        // Only remove the table entry that matches this launch: the late exit of an old process must not erase the new process's record.
        if processes[pluginID]?.processIdentifier == pid {
            processes.removeValue(forKey: pluginID)
        }
        exitContinuation.yield(
            DevicePluginExitEvent(pluginID: pluginID, pid: pid, terminationStatus: status))
    }

    // MARK: - Output capture

    private func installReader(
        _ handle: FileHandle,
        stream: DevicePluginOutputStream,
        pluginID: String,
        generation: Int
    ) {
        // readabilityHandler is called back on a libdispatch queue: carry only Sendable values into the actor.
        // Empty availableData means EOF -- the handler must be removed synchronously on the callback thread: after EOF
        // Foundation keeps triggering the callback, and if we waited for the actor side's first EOF task to remove it, under high load
        // a large number of empty-read tasks would pile up and drag down pipe delivery.
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            let reachedEOF = data.isEmpty
            if reachedEOF {
                handle.readabilityHandler = nil
            }
            Task {
                await self?.receiveOutput(
                    pluginID: pluginID,
                    stream: stream,
                    data: data,
                    handle: handle,
                    generation: generation)
            }
        }
    }

    private func receiveOutput(
        pluginID: String,
        stream: DevicePluginOutputStream,
        data: Data,
        handle: FileHandle,
        generation: Int
    ) {
        guard outputGenerations[pluginID] == generation else {
            // Late data of an old process: EOF still has to wrap up the read end (prevent handle leaks); residual partial lines are not flushed,
            // and pendingLines is not touched -- it already holds the new process's line-splitting buffer.
            if data.isEmpty {
                closeReader(handle: handle)
            }
            return
        }
        guard !data.isEmpty else {
            // EOF: the residual partial line lands as the last line, and the read end is wrapped up. Handler removal happens on the callback thread, and here
            // it is removed once more as a safeguard (when a repeated EOF task arrives the residual line has already been removed, idempotent).
            if let remainder = pendingLines[pluginID]?.removeValue(forKey: stream), !remainder.isEmpty {
                outputContinuation.yield(
                    DevicePluginOutputEvent(
                        pluginID: pluginID,
                        stream: stream,
                        lines: [String(decoding: remainder, as: UTF8.self)]))
            }
            closeReader(handle: handle)
            return
        }
        var buffer = pendingLines[pluginID]?[stream] ?? []
        buffer.append(contentsOf: data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[..<newline], as: UTF8.self))
            buffer.removeSubrange(...newline)
        }
        while buffer.count > Self.maxPendingLineBytes {
            lines.append(String(decoding: buffer.prefix(Self.maxPendingLineBytes), as: UTF8.self))
            buffer.removeFirst(Self.maxPendingLineBytes)
        }
        pendingLines[pluginID, default: [:]][stream] = buffer
        if !lines.isEmpty {
            outputContinuation.yield(DevicePluginOutputEvent(pluginID: pluginID, stream: stream, lines: lines))
        }
    }

    private func closeReader(handle: FileHandle) {
        handle.readabilityHandler = nil
        try? handle.close()
    }
}
