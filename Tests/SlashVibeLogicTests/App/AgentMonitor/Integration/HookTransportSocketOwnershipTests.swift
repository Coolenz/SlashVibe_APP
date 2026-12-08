import Darwin
import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
import SlashVibeInfrastructure

/// HookTransport socket ownership regression: do not steal the bind when a live instance is on the path, and do not unlink the other party's path on exit.
///
/// If the test host process started the transport with an unconditional unlink + bind, it would push the running app's
/// listener into an anonymous inode, and provider frames would silently lose their connection with refused from then on (Codex and Claude would both go mute).
@Suite struct HookTransportSocketOwnershipTests {

    private let dir: URL

    init() throws {
        // sockaddr_un.sun_path is limited to 104 bytes: the directory name must be short, otherwise ensureListening
        // silently skips on the path-too-long guard (the test once failed falsely because of this).
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.dir = dir
    }

    /// Create a real listening socket on path and return the fd (the caller is responsible for close).
    private func makeListener(at path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        _ = unlink(path)
        _ = path.withCString { cString in
            strncpy(&address.sun_path.0, cString, capacity - 1)
        }
        let bindResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                bind(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bindResult == 0)
        try #require(listen(fd, 8) == 0)
        return fd
    }

    private func canConnect(to path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        _ = path.withCString { cString in
            strncpy(&address.sun_path.0, cString, capacity - 1)
        }
        let result = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }

    @Test
    func liveOwnerKeepsSocketWhenSecondTransportStarts() async throws {
        let path = dir.appendingPathComponent("owned.sock").path
        let ownerFD = try makeListener(at: path)

        let second = HookTransport(sockets: [.codex: URL(fileURLWithPath: path)])
        await second.activate()
        // Give the ensureListening detached task a moment to make the "has peer → skip" decision
        try await Task.sleep(for: .milliseconds(300))
        await second.shutdown()

        // Key assertion: the path was not stolen (the file is still there, still connects to the original listener), and second.shutdown() also did not unlink it
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(canConnect(to: path))
        close(ownerFD)
    }

    @Test
    func staleSocketFileIsTakenOverAndCleanedOnStop() async throws {
        let path = dir.appendingPathComponent("stale.sock").path
        // Dead file: no listener at all
        FileManager.default.createFile(atPath: path, contents: nil)

        let transport = HookTransport(sockets: [.codex: URL(fileURLWithPath: path)])
        await transport.activate()
        // Wait for bind to complete: poll until the path is connectable (the predicate only holds after the target transition completes)
        var connected = false
        for _ in 0..<40 {
            if canConnect(to: path) { connected = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(connected)

        await transport.shutdown()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test
    func deactivateKeepsFrameStreamUsableAfterRestart() async throws {
        let path = dir.appendingPathComponent("restart.sock").path
        let transport = HookTransport(sockets: [.codex: URL(fileURLWithPath: path)])
        let frames = await transport.frames
        await transport.activate()
        defer { Task { await transport.shutdown() } }

        try await waitUntilSocketIsConnectable(path)
        try sendEnvelope(to: path, promptID: "first")
        let first = try #require(await nextFrame(from: frames))
        #expect(first.1.context.cwd == "/tmp/first")

        await transport.deactivate()
        #expect(!FileManager.default.fileExists(atPath: path))

        await transport.activate()
        try await waitUntilSocketIsConnectable(path)
        try sendEnvelope(to: path, promptID: "second")
        let second = try #require(await nextFrame(from: frames))
        #expect(second.1.context.cwd == "/tmp/second")
    }

    @Test
    func suspendClosesIdleConnectionWithoutWaitingForPeer() async throws {
        let path = dir.appendingPathComponent("idle.sock").path
        let transport = HookTransport(sockets: [.codex: URL(fileURLWithPath: path)])
        await transport.activate()
        try await waitUntilSocketIsConnectable(path)
        let peerFD = try openConnection(to: path)
        defer { close(peerFD) }

        // The peer sends no bytes; suspend must still reclaim the reader without depending on the peer disconnecting first.
        await transport.deactivate()
        #expect(!FileManager.default.fileExists(atPath: path))
        await transport.shutdown()
    }

    @Test
    func sendResponseWritesLargeFrameCompletely() async throws {
        let path = dir.appendingPathComponent("write.sock").path
        let transport = HookTransport(sockets: [.codex: URL(fileURLWithPath: path)])
        let frames = await transport.frames
        await transport.activate()
        defer { Task { await transport.shutdown() } }

        try await waitUntilSocketIsConnectable(path)
        let peerFD = try openConnection(to: path)
        defer { close(peerFD) }
        try sendEnvelope(on: peerFD, promptID: "write")
        let frame = try #require(await nextFrame(from: frames))

        let payload = Data(repeating: 0x41, count: 512 * 1024)
        let expected = payload + Data([0x0A])
        let reader = Task { readExactly(expected.count, from: peerFD) }
        #expect(await transport.sendResponse(payload, on: frame.0))
        #expect(await reader.value == expected)
    }

    private func waitUntilSocketIsConnectable(_ path: String) async throws {
        for _ in 0..<40 {
            if canConnect(to: path) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw TestTimeout()
    }

    private func sendEnvelope(to path: String, promptID: String) throws {
        let fd = try openConnection(to: path)
        defer { close(fd) }
        try sendEnvelope(on: fd, promptID: promptID)
    }

    private func sendEnvelope(on fd: Int32, promptID: String) throws {
        let envelope = "{\"payload\":{\"prompt_id\":\"\(promptID)\"},\"context\":{\"captured_at\":\"2026-01-01T00:00:00Z\",\"cwd\":\"/tmp/\(promptID)\"},\"deliveryMode\":\"fireAndForget\"}\n"
        let data = Data(envelope.utf8)
        let sent = data.withUnsafeBytes { buffer in
            write(fd, buffer.baseAddress!, buffer.count)
        }
        try #require(sent == data.count)
    }

    private func readExactly(_ count: Int, from fd: Int32) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while result.count < count {
            let readCount = read(fd, &buffer, min(buffer.count, count - result.count))
            guard readCount > 0 else { break }
            result.append(contentsOf: buffer.prefix(readCount))
        }
        return result
    }

    private func openConnection(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = path.withCString { cString in
            strncpy(&address.sun_path.0, cString, MemoryLayout.size(ofValue: address.sun_path) - 1)
        }
        let connected = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        return fd
    }

    private func nextFrame(
        from stream: AsyncStream<(HookTransportConnectionID, HookIngestFrame)>
    ) async -> (HookTransportConnectionID, HookIngestFrame)? {
        await withTaskGroup(of: (HookTransportConnectionID, HookIngestFrame)?.self) { group in
            group.addTask { for await frame in stream { return frame }; return nil }
            group.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private struct TestTimeout: Error {}
}
