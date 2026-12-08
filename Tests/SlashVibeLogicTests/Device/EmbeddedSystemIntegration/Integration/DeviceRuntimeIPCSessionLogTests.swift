import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore
@testable import SlashVibeDeviceClient

/// Session log forensics: one disconnect leaves exactly one end entry on each side, and the reason and level can be read directly from the log afterwards.
/// For line vocabulary and levels see device-runtime-ipc-v1 "Logging and troubleshooting".
@Suite
struct DeviceRuntimeIPCSessionLogTests {
    private enum RawSocketError: Error {
        case failed(Int32)
    }

    private func waitForLog(
        in logs: LogCapture, timeout: TimeInterval = 5, _ predicate: @Sendable (String) -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if logs.messages().contains(where: predicate) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func sessionEndLines(
        of logs: LogCapture, side: String
    ) -> [(message: String, level: LogLevel)] {
        logs.all().filter { $0.message.hasPrefix("ipc.session end side=\(side)") }
    }

    /// Raw socket client: bypasses the client and writes bytes directly to the server, closing right after writing.
    private func sendRaw(_ bytes: Data, to socketPath: String) throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw RawSocketError.failed(errno) }
        defer { Darwin.close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        precondition(pathBytes.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw RawSocketError.failed(errno) }
        let written = bytes.withUnsafeBytes { raw in
            Darwin.write(descriptor, raw.baseAddress, raw.count)
        }
        #expect(written == bytes.count)
    }

    // MARK: - helper side

    /// helper side: a normal host disconnect and an invalid frame header must each leave exactly one end, with reason and level.
    @Test
    func helperSessionEndIsLoggedExactlyOnce() async throws {
        let peerLogs = LogCapture()
        let peerHarness = DeviceRuntimeIPCContractHarness(log: peerLogs.handler)
        defer { peerHarness.cleanup() }
        try await peerHarness.start()

        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: peerHarness.socketPath)
        let startedLogged = await waitForLog(in: peerLogs) { $0 == "ipc.session start side=helper" }
        #expect(startedLogged)
        await client.shutdown()

        // A host disconnect is the helper's normal wrap-up: leave only one end entry, not recorded as a send-side close.
        let endedLogged = await waitForLog(in: peerLogs) {
            $0.contains("ipc.session end side=helper cause=peerClosed")
        }
        #expect(endedLogged)
        try? await Task.sleep(for: .milliseconds(200))
        let ends = sessionEndLines(of: peerLogs, side: "helper")
        #expect(ends.count == 1)
        #expect(ends.first?.level == .notice)
        #expect(!peerLogs.messages().contains { $0.contains("senderClosed") })
        await peerHarness.server.stop()

        let malformedLogs = LogCapture()
        let malformedHarness = DeviceRuntimeIPCContractHarness(log: malformedLogs.handler)
        defer { malformedHarness.cleanup() }
        try await malformedHarness.start()

        // Payload length exceeds the limit: the frame header is already invalid, and the frame boundary can no longer be located on this connection.
        var header = DeviceRuntimeIPCFrame(channel: .control, kind: .message, payload: Data()).encoded
        header.replaceSubrange(0..<4, with: Data([0xFF, 0xFF, 0xFF, 0xFF]))
        try sendRaw(header, to: malformedHarness.socketPath)

        let decodeEndedLogged = await waitForLog(in: malformedLogs) {
            $0.contains("ipc.session end side=helper cause=frameDecode")
        }
        #expect(decodeEndedLogged)
        try? await Task.sleep(for: .milliseconds(200))
        let decodeEnds = sessionEndLines(of: malformedLogs, side: "helper")
        #expect(decodeEnds.count == 1)
        #expect(decodeEnds.first?.level == .error)
        await malformedHarness.server.stop()
    }

    // MARK: - host side

    /// host side: a new session being established can be looked up afterwards; peerClosed and explicit shutdown each leave exactly one end.
    @Test
    func hostSessionStartAndEndAreLoggedExactlyOnce() async throws {
        let peerLogs = LogCapture()
        let peerHarness = DeviceRuntimeIPCContractHarness()
        defer { peerHarness.cleanup() }
        try await peerHarness.start()

        let peerClient = DeviceRuntimeIPCClient(log: peerLogs.handler)
        try await peerClient.connect(socketPath: peerHarness.socketPath)

        // Whether a new session was established must be checkable afterwards: start is logged at the persisted level.
        let starts = peerLogs.all().filter { $0.message.hasPrefix("ipc.session start side=host") }
        #expect(starts.map(\.message) == ["ipc.session start side=host session=#1"])
        #expect(starts.first?.level == .notice)

        await peerHarness.server.stop()
        let endedLogged = await waitForLog(in: peerLogs) {
            $0.contains("ipc.session end side=host session=#1 cause=peerClosed")
        }
        #expect(endedLogged)
        await peerClient.shutdown()
        let peerEnds = sessionEndLines(of: peerLogs, side: "host")
        #expect(peerEnds.count == 1)
        #expect(peerEnds.first?.level == .notice)

        let shutdownLogs = LogCapture()
        let shutdownHarness = DeviceRuntimeIPCContractHarness()
        defer { shutdownHarness.cleanup() }
        try await shutdownHarness.start()

        let shutdownClient = DeviceRuntimeIPCClient(log: shutdownLogs.handler)
        try await shutdownClient.connect(socketPath: shutdownHarness.socketPath)
        await shutdownClient.shutdown()
        // Leave time for the read loop to be woken by the closed fd: a normal exit must not emit another disconnect log.
        try? await Task.sleep(for: .milliseconds(200))

        let shutdownEnds = sessionEndLines(of: shutdownLogs, side: "host")
        #expect(shutdownEnds.map(\.message) == ["ipc.session end side=host session=#1 cause=shutdown"])
        #expect(shutdownEnds.first?.level == .info)
        await shutdownHarness.server.stop()
    }

    // MARK: - supervisor

    @Test
    func supervisorLogsStderrAndExitReasonOnBootstrapFailure() async throws {
        // Self-built fake helper: writes one stderr line then exits with a nonzero code, equivalent to a real helper failing at startup.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dr-ipc-fake-helper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fake-helper")
        try "#!/bin/sh\necho 'fake-helper: cannot serve' >&2\nexit 3\n".write(
            to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let hostLogs = LogCapture()
        let client = DeviceRuntimeIPCClient(log: hostLogs.handler)
        // The handshake wait window must be clearly longer than the time the script takes from launch to exiting on its own (measured median of the temp script is about 0.4 s):
        // if the window arrives first, the helper gets killed by SIGTERM after the timeout, and its own exit code would not be seen.
        let supervisor = DeviceRuntimeHelperSupervisor(
            client: client,
            configuration: .init(
                helperExecutableURL: script,
                restartBackoffSeconds: [0.2],
                attachTimeoutSeconds: 2),
            log: hostLogs.handler)
        await supervisor.start()
        let launchFailedLogged = await waitForLog(in: hostLogs, timeout: 10) {
            $0.contains("deviceRuntime.helper launch failed") && $0.contains("attempt=#1")
        }
        #expect(launchFailedLogged)
        await supervisor.stop()
        await client.shutdown()

        let entries = hostLogs.all()
        #expect(entries.contains {
            $0.message.contains("deviceRuntime.helper stderr pid=")
                && $0.message.contains("fake-helper: cannot serve")
                && $0.level == .notice
        })
        #expect(entries.contains {
            $0.message.contains("deviceRuntime.helper exited unexpectedly pid=")
                && $0.message.contains("exit=code(3)")
                && $0.message.contains("attempt=#1")
                && $0.level == .error
        })
        #expect(entries.contains {
            $0.message.contains("deviceRuntime.helper launch failed pid=")
                && $0.message.contains("attempt=#1")
                && $0.message.contains("next_in_ms=200")
        })
    }

    // MARK: - Event queue overflow

    /// Drop-oldest streams keep the newest frames within the limit and carry the gap on the next envelope;
    /// latest-wins streams (connection state, capabilities, display channel) coalesce and never report a gap.
    @Test
    func senderAttachesDropGapAndCoalescesLatestWins() async throws {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { Darwin.close(pair[0]); Darwin.close(pair[1]) }
        let sender = DeviceRuntimeIPCSender(fd: pair[0], limits: .init(eventFramesPerStream: 1), onClosed: {})
        func frame(_ stream: DeviceRuntimeIPCStream, _ generation: UInt64) throws -> Data {
            let observation = ScreenInboundObservation(
                event: .inputStateInvalidated, bindingGeneration: EndpointBindingGeneration(rawValue: generation))
            return try JSONEncoder().encode(DeviceRuntimeIPCEventEnvelope(
                stream: stream.rawValue, payload: try JSONEncoder().encode(observation)))
        }
        // The writer is not started yet, so nothing drains the queues while the burst is enqueued: the queue limit alone decides what survives.
        for generation: UInt64 in 1...3 {
            await sender.enqueueEvent(.inboundEvents, payload: try frame(.inboundEvents, generation))
        }
        for generation: UInt64 in 1...2 {
            await sender.enqueueEvent(.displayChannelStates, payload: try frame(.displayChannelStates, generation))
        }
        await sender.start()
        // A frame enqueued after `start()` is what wakes the writer; by then the queues above are already in their final state.
        // It lands on its own stream so it cannot disturb the counts under test.
        await sender.enqueueEvent(.settingsResponses, payload: try frame(.settingsResponses, 1))

        var decoder = DeviceRuntimeIPCFrameDecoder()
        var envelopes: [DeviceRuntimeIPCEventEnvelope] = []
        var buffer = [UInt8](repeating: 0, count: 65536)
        while envelopes.count < 3 {
            let count = Darwin.read(pair[1], &buffer, buffer.count)
            #expect(count > 0)
            for decoded in try decoder.append(Data(buffer[0..<count])) {
                envelopes.append(try JSONDecoder().decode(DeviceRuntimeIPCEventEnvelope.self, from: decoded.payload))
            }
        }
        await sender.close()

        let inbound = envelopes.filter { $0.stream == DeviceRuntimeIPCStream.inboundEvents.rawValue }
        #expect(inbound.count == 1)
        #expect(inbound.first?.dropped == 2)
        let channel = envelopes.filter { $0.stream == DeviceRuntimeIPCStream.displayChannelStates.rawValue }
        #expect(channel.count == 1)
        #expect(channel.first?.dropped == nil)
    }
}
