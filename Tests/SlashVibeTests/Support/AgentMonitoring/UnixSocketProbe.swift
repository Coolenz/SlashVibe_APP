import Darwin
import Foundation
import Testing

/// Tells a listening Unix socket from its file. The file appears when the socket is bound, a moment before it listens,
/// and a client refused in between reports nothing: the hook relay exits 0 with its frame undelivered. A test that is
/// about to connect waits for `waitUntilTakingConnections`, never for the file.
enum UnixSocketProbe {
    /// Waits until the socket at the path takes connections, and fails the test when it does not within five seconds.
    /// `what` names the socket in that failure.
    static func waitUntilTakingConnections(atPath path: String, _ what: String) async throws {
        let open = await eventuallyHolds(what) { takesConnections(atPath: path) }
        try #require(open)
    }

    /// Connects to the socket at the path and closes the connection at once; false when nothing takes it. `HookTransport`
    /// sees the connection as a relay that left without a frame.
    private static func takesConnections(atPath path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return false }
        _ = path.withCString { strncpy(&address.sun_path.0, $0, capacity - 1) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }
}
