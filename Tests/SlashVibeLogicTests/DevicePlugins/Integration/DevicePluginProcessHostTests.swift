import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

// Real-process acceptance: a shell script as the plugin entry.
@Suite
struct DevicePluginProcessHostTests {
    actor ExitCollector {
        private(set) var events: [DevicePluginExitEvent] = []

        func collect(_ stream: AsyncStream<DevicePluginExitEvent>) {
            Task {
                for await event in stream {
                    await self.append(event)
                }
            }
        }

        private func append(_ event: DevicePluginExitEvent) {
            events.append(event)
        }

        func contains(pluginID: String) -> Bool {
            events.contains { $0.pluginID == pluginID }
        }

        func event(pluginID: String) -> DevicePluginExitEvent? {
            events.first { $0.pluginID == pluginID }
        }

        func count(pluginID: String) -> Int {
            events.filter { $0.pluginID == pluginID }.count
        }
    }

    actor OutputCollector {
        private(set) var events: [DevicePluginOutputEvent] = []

        func collect(_ stream: AsyncStream<DevicePluginOutputEvent>) {
            Task {
                for await event in stream {
                    await self.append(event)
                }
            }
        }

        private func append(_ event: DevicePluginOutputEvent) {
            events.append(event)
        }

        func lines(pluginID: String, stream: DevicePluginOutputStream) -> [String] {
            events
                .filter { $0.pluginID == pluginID && $0.stream == stream }
                .flatMap(\.lines)
        }

        func hasLine(pluginID: String, stream: DevicePluginOutputStream, _ line: String) -> Bool {
            lines(pluginID: pluginID, stream: stream).contains(line)
        }

        func count(pluginID: String, stream: DevicePluginOutputStream, line: String) -> Int {
            lines(pluginID: pluginID, stream: stream).filter { $0 == line }.count
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 10,
        _ condition: @escaping () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while clock.now < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition not met within \(timeout)s")
    }

    /// Creates a plugin directory whose entry is a `sleep` script.
    private func makeSleeperPlugin(id: String) throws -> DiscoveredDevicePlugin {
        try makeScriptPlugin(id: id, script: "#!/bin/sh\nsleep 30\n")
    }

    private func makeScriptPlugin(id: String, script: String) throws -> DiscoveredDevicePlugin {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-host-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entry = directory.appendingPathComponent("run.sh")
        try script.write(to: entry, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: entry.path)
        return DiscoveredDevicePlugin(
            manifest: try DevicePluginManifest(id: id, displayName: id, entry: "run.sh", version: "1.0.0"),
            directory: directory)
    }

    @Test
    func terminatePluginTargetsOnlyTheNamedProcess() async throws {
        let host = DevicePluginProcessHost()
        let collector = ExitCollector()
        await collector.collect(host.exitEvents)
        let first = try makeSleeperPlugin(id: "a.first")
        let second = try makeSleeperPlugin(id: "a.second")
        _ = try await host.launch(plugin: first, command: DevicePluginLaunchCommand(executableURL: first.directory.appendingPathComponent(first.manifest.entry)), environment: [:])
        _ = try await host.launch(plugin: second, command: DevicePluginLaunchCommand(executableURL: second.directory.appendingPathComponent(second.manifest.entry)), environment: [:])

        await host.terminate(pluginID: "a.first")
        try await waitUntil { await collector.contains(pluginID: "a.first") }
        // The survivor received no exit event and can still be wrapped up normally with terminate -- proving only the target was killed.
        #expect(await collector.contains(pluginID: "a.second") == false)
        await host.terminate(pluginID: "a.second")
        try await waitUntil { await collector.contains(pluginID: "a.second") }
    }

    @Test
    func externalKillReportsExit() async throws {
        let host = DevicePluginProcessHost()
        let collector = ExitCollector()
        await collector.collect(host.exitEvents)
        let output = OutputCollector()
        await output.collect(host.outputEvents)
        // Output written before being killed externally is delivered as usual.
        let plugin = try makeScriptPlugin(
            id: "a.killed",
            script: "#!/bin/sh\necho before\nsleep 30\n")

        let pid = try await host.launch(plugin: plugin, command: DevicePluginLaunchCommand(executableURL: plugin.directory.appendingPathComponent(plugin.manifest.entry)), environment: [:])
        try await waitUntil {
            await output.hasLine(pluginID: "a.killed", stream: .standardOutput, "before")
        }
        kill(pid, SIGKILL)
        try await waitUntil { await collector.contains(pluginID: "a.killed") }
        // The event carries the pid of the initiating process itself: process management uses it to match which launch it was.
        #expect(await collector.event(pluginID: "a.killed")?.pid == pid)
        #expect(await output.lines(pluginID: "a.killed", stream: .standardOutput) == ["before"])
    }

    @Test
    func terminateReportsExitAndReleasesTheSlot() async throws {
        let host = DevicePluginProcessHost()
        let collector = ExitCollector()
        await collector.collect(host.exitEvents)
        let output = OutputCollector()
        await output.collect(host.outputEvents)
        // Exits only about 1 second after receiving SIGTERM: leaves a window for "stop signal sent, not yet exited".
        // ready is printed after the trap is installed -- the signal must wait for it, otherwise the shell has not yet reached the trap.
        let plugin = try makeScriptPlugin(
            id: "a.stopping",
            script: """
            #!/bin/sh
            sleep 20 &
            child=$!
            trap 'kill "$child" 2>/dev/null; sleep 1; exit 0' TERM
            echo ready
            wait "$child"
            """)
        let command = DevicePluginLaunchCommand(executableURL: plugin.directory.appendingPathComponent(plugin.manifest.entry))

        let pid = try await host.launch(plugin: plugin, command: command, environment: [:])
        try await waitUntil { await output.count(pluginID: "a.stopping", stream: .standardOutput, line: "ready") == 1 }
        await host.terminate(pluginID: "a.stopping")
        // The table entry is kept until the exit event: launching again before exit is rejected as single-flight.
        await #expect(throws: DevicePluginProcessError.self) {
            _ = try await host.launch(plugin: plugin, command: command, environment: [:])
        }

        try await waitUntil { await collector.contains(pluginID: "a.stopping") }
        #expect(await collector.event(pluginID: "a.stopping")?.pid == pid)
        // After the exit event arrives the table entry is released: the same id can be launched again.
        _ = try await host.launch(plugin: plugin, command: command, environment: [:])
        try await waitUntil { await output.count(pluginID: "a.stopping", stream: .standardOutput, line: "ready") == 2 }
        await host.terminate(pluginID: "a.stopping")
        try await waitUntil { await collector.count(pluginID: "a.stopping") == 2 }
    }

    @Test
    func forceTerminateEndsProcessThatIgnoresSIGTERM() async throws {
        let host = DevicePluginProcessHost()
        let collector = ExitCollector()
        await collector.collect(host.exitEvents)
        let output = OutputCollector()
        await output.collect(host.outputEvents)
        // After exec SIGTERM is still ignored and there is no child process any more: it is exactly this one process that SIGKILL ended.
        // ready is printed after the trap is installed, ensuring the ignored state is already in effect when the signal arrives.
        let plugin = try makeScriptPlugin(
            id: "a.stubborn",
            script: "#!/bin/sh\ntrap '' TERM\necho ready\nexec sleep 20\n")

        let pid = try await host.launch(plugin: plugin, command: DevicePluginLaunchCommand(executableURL: plugin.directory.appendingPathComponent(plugin.manifest.entry)), environment: [:])
        try await waitUntil {
            await output.count(pluginID: "a.stubborn", stream: .standardOutput, line: "ready") == 1
        }
        await host.terminate(pluginID: "a.stubborn")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await collector.contains(pluginID: "a.stubborn") == false)

        await host.forceTerminate(pluginID: "a.stubborn")
        try await waitUntil { await collector.contains(pluginID: "a.stubborn") }
        #expect(await collector.event(pluginID: "a.stubborn")?.pid == pid)
    }

    @Test
    func missingEntryThrows() async throws {
        let host = DevicePluginProcessHost()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-plugin-host-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plugin = DiscoveredDevicePlugin(
            manifest: try DevicePluginManifest(id: "a.missing", displayName: "m", entry: "absent.sh", version: "1.0.0"),
            directory: directory)

        await #expect(throws: DevicePluginProcessError.self) {
            _ = try await host.launch(plugin: plugin, command: DevicePluginLaunchCommand(executableURL: plugin.directory.appendingPathComponent(plugin.manifest.entry)), environment: [:])
        }
    }

    @Test
    func capturedOutputArrivesAsTaggedLinesWithEofRemainderFlushed() async throws {
        let host = DevicePluginProcessHost()
        let collector = OutputCollector()
        await collector.collect(host.outputEvents)
        let plugin = try makeScriptPlugin(
            id: "a.talker",
            script: """
            #!/bin/sh
            echo first
            printf 'tail without newline'
            echo oops 1>&2
            """)

        _ = try await host.launch(plugin: plugin, command: DevicePluginLaunchCommand(executableURL: plugin.directory.appendingPathComponent(plugin.manifest.entry)), environment: [:])

        // The residual line is flushed after the process exits (EOF), and waiting for it to appear means both stdout lines are complete. A real process
        // spawn + draining two pipes has large wall-clock fluctuation under full parallel-shard load, so this case relaxes its budget separately.
        try await waitUntil(timeout: 30) {
            await collector.hasLine(pluginID: "a.talker", stream: .standardOutput, "tail without newline")
        }
        #expect(await collector.lines(pluginID: "a.talker", stream: .standardOutput) == ["first", "tail without newline"])
        #expect(await collector.lines(pluginID: "a.talker", stream: .standardError) == ["oops"])
    }
}
