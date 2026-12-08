import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct ScreenDebugControlServerTests {
    @Test
    func usesIndependentProtectedSocketAndStrictSchema() async throws {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("svdbg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("screen-debug.sock")
        let server = ScreenDebugControlServer(
            socketURL: socket,
            lockURL: directory.appendingPathComponent("screen-debug.lock"),
            handler: { request in ScreenDebugControlResponse(id: request.id, ok: true) }
        )
        try await server.start()
        defer { Task { await server.stop() } }

        var status = stat()
        #expect(lstat(socket.path, &status) == 0)
        #expect(status.st_mode & 0o777 == 0o600)

        let valid = ScreenDebugControlRequest(
            id: UUID(),
            command: .input,
            input: .pressPrimary
        )
        let validResponse = try await exchange(
            try JSONEncoder().encode(valid),
            socketPath: socket.path
        )
        #expect(try JSONDecoder().decode(ScreenDebugControlResponse.self, from: validResponse).ok)

        let invalid = Data("{\"version\":1,\"id\":\"\(UUID())\",\"command\":\"inspect\",\"ota\":true}".utf8)
        let invalidResponse = try await exchange(invalid, socketPath: socket.path)
        let decoded = try JSONDecoder().decode(ScreenDebugControlResponse.self, from: invalidResponse)
        #expect(!decoded.ok)
        #expect(decoded.error?.code == "invalid_request")
        await server.stop()
    }
}

private func exchange(_ data: Data, socketPath: String) async throws -> Data {
    try await Task.detached {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { Darwin.close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = socketPath.withCString {
            strncpy(&address.sun_path.0, $0, MemoryLayout.size(ofValue: address.sun_path) - 1)
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw CocoaError(.fileNoSuchFile) }
        var request = data
        request.append(0x0A)
        _ = request.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        var response = Data()
        var byte: UInt8 = 0
        while Darwin.read(fd, &byte, 1) == 1, byte != 0x0A { response.append(byte) }
        return response
    }.value
}
