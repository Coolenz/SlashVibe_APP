import Darwin
import Foundation

enum DeviceBridgeSocketClient {
    static func exchange(
        _ request: Data,
        socketPath: String,
        connectTimeout: TimeInterval,
        requestWriteTimeout: TimeInterval,
        responseTimeout: TimeInterval,
        maximumResponseBytes: Int
    ) throws -> Data {
        try validateSocketPath(socketPath)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(errno)
        }
        defer { Darwin.close(descriptor) }

        var enabled: Int32 = 1
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(errno)
        }

        try connect(
            descriptor: descriptor,
            socketPath: socketPath,
            timeout: connectTimeout
        )
        var peerUserID: uid_t = 0
        var peerGroupID: gid_t = 0
        guard getpeereid(descriptor, &peerUserID, &peerGroupID) == 0,
              peerUserID == geteuid() else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.peerValidationFailed
        }

        var framedRequest = request
        framedRequest.append(0x0A)
        try writeAll(
            framedRequest,
            descriptor: descriptor,
            deadline: deadline(after: requestWriteTimeout)
        )
        return try readLine(
            descriptor: descriptor,
            deadline: deadline(after: responseTimeout),
            maximumBytes: maximumResponseBytes
        )
    }

    private static func validateSocketPath(_ path: String) throws {
        var socketStatus = stat()
        guard lstat(path, &socketStatus) == 0,
              socketStatus.st_uid == geteuid(),
              socketStatus.st_mode & S_IFMT == S_IFSOCK,
              socketStatus.st_mode & 0o777 == 0o600 else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.unsafeSocketPath
        }

        var directoryStatus = stat()
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent().path
        guard lstat(directory, &directoryStatus) == 0,
              directoryStatus.st_uid == geteuid(),
              directoryStatus.st_mode & S_IFMT == S_IFDIR,
              directoryStatus.st_mode & 0o777 == 0o700 else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.unsafeSocketPath
        }
    }

    private static func connect(
        descriptor: Int32,
        socketPath: String,
        timeout: TimeInterval
    ) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.socketPathTooLong
        }
        _ = withUnsafeMutablePointer(to: &address.sun_path.0) { destination in
            pathBytes.withUnsafeBufferPointer { source in
                memcpy(destination, source.baseAddress, source.count)
            }
        }

        let originalFlags = fcntl(descriptor, F_GETFL, 0)
        guard originalFlags >= 0,
              fcntl(descriptor, F_SETFL, originalFlags | O_NONBLOCK) == 0 else {
            throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(errno)
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_un>.size)
                )
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else {
                throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(errno)
            }
            try waitForEvent(
                descriptor: descriptor,
                events: Int16(POLLOUT),
                deadline: deadline(after: timeout),
                timeoutError: .connectionFailed(ETIMEDOUT)
            )
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(
                descriptor,
                SOL_SOCKET,
                SO_ERROR,
                &socketError,
                &length
            ) == 0,
                  socketError == 0 else {
                throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(
                    socketError == 0 ? errno : socketError
                )
            }
        }
    }

    private static func writeAll(
        _ data: Data,
        descriptor: Int32,
        deadline: UInt64
    ) throws {
        try data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                try waitForEvent(
                    descriptor: descriptor,
                    events: Int16(POLLOUT),
                    deadline: deadline,
                    timeoutError: .requestWriteFailed(ETIMEDOUT)
                )
                let count = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: offset),
                    bytes.count - offset
                )
                if count > 0 {
                    offset += count
                } else if count < 0, errno == EINTR {
                    continue
                } else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                } else {
                    throw ScreenFirmwareUpdateOTACommand.CommandError.requestWriteFailed(errno)
                }
            }
        }
    }

    private static func readLine(
        descriptor: Int32,
        deadline: UInt64,
        maximumBytes: Int
    ) throws -> Data {
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while response.count <= maximumBytes {
            try waitForEvent(
                descriptor: descriptor,
                events: Int16(POLLIN),
                deadline: deadline,
                timeoutError: .responseTimedOut
            )
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 {
                response.append(contentsOf: buffer.prefix(count))
                if let newline = response.firstIndex(of: 0x0A) {
                    guard newline <= maximumBytes,
                          response.suffix(from: response.index(after: newline)).isEmpty else {
                        throw ScreenFirmwareUpdateOTACommand.CommandError.malformedResponse
                    }
                    return Data(response.prefix(upTo: newline))
                }
                continue
            }
            if count == 0 {
                throw ScreenFirmwareUpdateOTACommand.CommandError.malformedResponse
            }
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
            throw ScreenFirmwareUpdateOTACommand.CommandError.malformedResponse
        }
        throw ScreenFirmwareUpdateOTACommand.CommandError.responseTooLarge
    }

    private static func waitForEvent(
        descriptor: Int32,
        events: Int16,
        deadline: UInt64,
        timeoutError: ScreenFirmwareUpdateOTACommand.CommandError
    ) throws {
        while true {
            let timeout = remainingMilliseconds(until: deadline)
            guard timeout > 0 else { throw timeoutError }
            var pollDescriptor = pollfd(fd: descriptor, events: events, revents: 0)
            let result = poll(&pollDescriptor, 1, timeout)
            if result > 0 {
                guard pollDescriptor.revents & Int16(POLLNVAL | POLLERR) == 0 else {
                    throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(ECONNRESET)
                }
                return
            }
            if result == 0 { throw timeoutError }
            if errno != EINTR {
                throw ScreenFirmwareUpdateOTACommand.CommandError.connectionFailed(errno)
            }
        }
    }

    private static func deadline(after interval: TimeInterval) -> UInt64 {
        let nanoseconds = UInt64(max(0, interval) * 1_000_000_000)
        return DispatchTime.now().uptimeNanoseconds &+ nanoseconds
    }

    private static func remainingMilliseconds(until deadline: UInt64) -> Int32 {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadline > now else { return 0 }
        let milliseconds = (deadline - now + 999_999) / 1_000_000
        return Int32(min(milliseconds, UInt64(Int32.max)))
    }
}
