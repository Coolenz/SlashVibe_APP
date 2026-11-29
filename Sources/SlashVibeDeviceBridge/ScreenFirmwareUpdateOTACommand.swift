import Darwin
import Foundation

enum ScreenFirmwareUpdateOTACommand {
    private enum Operation: String {
        case update
        case workflowStatus = "workflow-status"
        case cancelWaiting = "cancel-waiting"
        case workflowReconcile = "workflow-reconcile"
        case resetFailed = "reset-failed"
        case status
        case inspect
        case txusb
        case restart
        case preflight
        case install
        case reconcile

        var responseTimeout: TimeInterval {
            switch self {
            case .status, .inspect, .txusb, .restart, .preflight, .update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
                30
            case .reconcile:
                120
            case .install:
                30 * 60
            }
        }

        var isWorkflow: Bool { [.update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed].contains(self) }

        var requiresImage: Bool {
            self == .preflight || self == .install
        }
    }

    private struct Invocation {
        let operation: Operation
        let imagePath: String?
        let assetsPath: String?
        let target: DeviceFirmwareTarget?
        let manifestPath: String?
        let socketPath: String
    }

    fileprivate enum CommandError: Error, LocalizedError {
        case usage(String)
        case unsafeSocketPath
        case socketPathTooLong
        case connectionFailed(Int32)
        case peerValidationFailed
        case requestEncodingFailed
        case requestWriteFailed(Int32)
        case responseTimedOut
        case responseTooLarge
        case malformedResponse
        case responseVersionMismatch(Int)
        case responseIDMismatch

        var errorDescription: String? {
            switch self {
            case .usage(let detail):
                detail
            case .unsafeSocketPath:
                "The Screen OTA control path is not a private owner-owned Unix socket."
            case .socketPathTooLong:
                "The Screen OTA control socket path is too long."
            case .connectionFailed(let code):
                "Cannot connect to the SlashVibe Screen OTA service (errno \(code))."
            case .peerValidationFailed:
                "The Screen OTA service is not owned by the current user."
            case .requestEncodingFailed:
                "Cannot encode the Screen OTA request."
            case .requestWriteFailed(let code):
                "Cannot send the Screen OTA request (errno \(code))."
            case .responseTimedOut:
                "The Screen OTA service did not reach a terminal response before the deadline."
            case .responseTooLarge:
                "The Screen OTA response exceeded the local safety limit."
            case .malformedResponse:
                "The Screen OTA service returned a malformed response."
            case .responseVersionMismatch(let version):
                "Unsupported Screen OTA response version \(version)."
            case .responseIDMismatch:
                "The Screen OTA response does not match the current request."
            }
        }
    }

    private static let maximumResponseBytes = 256 * 1024
    private static let maximumImagePathBytes = 32 * 1024
    private static let connectTimeout: TimeInterval = 5
    private static let requestWriteTimeout: TimeInterval = 5

    static func run(arguments: [String]) -> Int32 {
        do {
            let invocation = try parse(arguments: arguments)
            let requestID = UUID()
            let request: Data
            do {
                request = try JSONEncoder().encode(
                    ScreenFirmwareUpdateControlRequest(
                        id: requestID,
                        command: controlCommand(for: invocation.operation),
                        path: invocation.imagePath,
                        assetsPath: invocation.assetsPath,
                        target: invocation.target,
                        manifestPath: invocation.manifestPath
                    )
                )
            } catch {
                throw CommandError.requestEncodingFailed
            }
            let response = try DeviceBridgeSocketClient.exchange(
                request,
                socketPath: invocation.socketPath,
                connectTimeout: connectTimeout,
                requestWriteTimeout: requestWriteTimeout,
                responseTimeout: invocation.operation.responseTimeout,
                maximumResponseBytes: maximumResponseBytes
            )
            let envelope = try validateResponse(response, for: invocation.operation, target: invocation.target)
            guard envelope.id == requestID else {
                throw CommandError.responseIDMismatch
            }
            writeStdout(response)
            return envelope.ok ? EXIT_SUCCESS : EXIT_FAILURE
        } catch let error as CommandError {
            writeError(error.localizedDescription)
            return exitCode(for: error)
        } catch {
            writeError(error.localizedDescription)
            return EX_SOFTWARE
        }
    }

    private static func parse(arguments: [String]) throws -> Invocation {
        guard arguments.first == "ota",
              arguments.count >= 2,
              let operation = Operation(rawValue: arguments[1]) else {
            throw CommandError.usage(usage)
        }

        var imagePath: String?
        var assetsPath: String?
        var target: DeviceFirmwareTarget?
        var manifestPath: String?
        var socketPath: String?
        var index = 2
        while index < arguments.count {
            let flag = arguments[index]
            guard ["--image", "--assets", "--socket-path", "--target", "--manifest"].contains(flag),
                  arguments.indices.contains(index + 1) else {
                throw CommandError.usage(usage)
            }
            let value = arguments[index + 1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !value.hasPrefix("--") else {
                throw CommandError.usage(usage)
            }
            if flag == "--target" {
                guard target == nil, let parsed = DeviceFirmwareTarget(rawValue: value) else { throw CommandError.usage(usage) }
                target = parsed
            } else if flag == "--manifest" {
                guard manifestPath == nil, value.hasPrefix("/"), value.utf8.count <= maximumImagePathBytes else {
                    throw CommandError.usage(usage)
                }
                manifestPath = value
            } else if flag == "--image" {
                guard imagePath == nil else { throw CommandError.usage(usage) }
                imagePath = value
            } else if flag == "--assets" {
                guard assetsPath == nil else { throw CommandError.usage(usage) }
                assetsPath = value
            } else {
                guard socketPath == nil else { throw CommandError.usage(usage) }
                socketPath = value
            }
            index += 2
        }

        if operation.requiresImage {
            if let imagePath {
                guard imagePath.hasPrefix("/"), imagePath.utf8.count <= maximumImagePathBytes else {
                    throw CommandError.usage(usage)
                }
            } else {
                guard target != nil, manifestPath == nil, assetsPath == nil else { throw CommandError.usage(usage) }
            }
        } else if imagePath != nil || assetsPath != nil {
            throw CommandError.usage(usage)
        }
        if let assetsPath {
            guard assetsPath.hasPrefix("/"), assetsPath.utf8.count <= maximumImagePathBytes else {
                throw CommandError.usage(usage)
            }
        }

        if let target {
            guard !operation.isWorkflow, operation != .restart, operation != .txusb,
                  target == .p4 ? manifestPath == nil : assetsPath == nil else { throw CommandError.usage(usage) }
        }
        if manifestPath != nil {
            guard target == .tx || target == .rx, operation.requiresImage else { throw CommandError.usage(usage) }
        }
        let resolvedSocketPath = socketPath ?? defaultSocketPath()
        guard resolvedSocketPath.hasPrefix("/") else {
            throw CommandError.usage(usage)
        }
        return Invocation(
            operation: operation,
            imagePath: imagePath,
            assetsPath: assetsPath,
            target: target,
            manifestPath: manifestPath,
            socketPath: resolvedSocketPath
        )
    }

    private static func controlCommand(
        for operation: Operation
    ) -> ScreenFirmwareUpdateControlCommand {
        switch operation {
        case .update: .update
        case .workflowStatus: .workflowStatus
        case .cancelWaiting: .cancelWaiting
        case .workflowReconcile: .workflowReconcile
        case .resetFailed: .resetFailed
        case .status:
            .status
        case .txusb:
            .txusb
        case .inspect:
            .inspect
        case .restart:
            .restart
        case .preflight:
            .preflight
        case .install:
            .install
        case .reconcile:
            .reconcile
        }
    }

    private static func validateResponse(
        _ data: Data,
        for operation: Operation,
        target: DeviceFirmwareTarget?
    ) throws -> ScreenFirmwareUpdateControlResponse {
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw CommandError.malformedResponse
        }
        guard let object = value as? [String: Any],
              Set(object.keys).isSubset(of: [
                "version", "id", "ok", "snapshot", "image", "activation",
                "confirmation", "inspection", "diagnostics", "error", "resources", "deviceSnapshot", "workflowSnapshot", "hallSnapshot",
              ]) else {
            throw CommandError.malformedResponse
        }
        let response: ScreenFirmwareUpdateControlResponse
        do {
            response = try JSONDecoder().decode(
                ScreenFirmwareUpdateControlResponse.self,
                from: data
            )
        } catch {
            throw CommandError.malformedResponse
        }
        guard response.version == ScreenFirmwareUpdateControlRequest.currentVersion else {
            throw CommandError.responseVersionMismatch(response.version)
        }
        if operation.isWorkflow {
            guard response.id != nil, response.snapshot == nil, response.deviceSnapshot == nil,
                  response.ok ? (response.error == nil && response.workflowSnapshot != nil) : response.error != nil else {
                throw CommandError.malformedResponse
            }
            return response
        }
        if let target {
            guard response.id != nil, response.snapshot == nil else { throw CommandError.malformedResponse }
            if response.ok {
                guard response.error == nil, let device = response.deviceSnapshot,
                      operation == .status || device.target == target else { throw CommandError.malformedResponse }
                if operation == .install || operation == .reconcile {
                    guard device.phase == .succeeded else { throw CommandError.malformedResponse }
                }
                if operation == .preflight && device.image == nil { throw CommandError.malformedResponse }
            } else if response.error == nil { throw CommandError.malformedResponse }
            return response
        }
        guard response.id != nil, response.snapshot != nil else {
            throw CommandError.malformedResponse
        }
        if response.ok {
            guard response.error == nil else { throw CommandError.malformedResponse }
            switch operation {
            case .update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
                throw CommandError.malformedResponse
            case .status, .restart:
                guard response.image == nil,
                      response.activation == nil,
                      response.confirmation == nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            case .txusb:
                guard response.diagnostics?.isEmpty == false else {
                    throw CommandError.malformedResponse
                }
            case .inspect:
                guard response.image == nil,
                      response.activation == nil,
                      response.confirmation == nil,
                      response.inspection != nil else {
                    throw CommandError.malformedResponse
                }
            case .preflight:
                guard response.image != nil,
                      response.activation == nil,
                      response.confirmation == nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            case .install:
                guard response.image != nil,
                      response.activation != nil,
                      response.confirmation != nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            case .reconcile:
                guard response.image == nil,
                      response.activation == nil,
                      response.confirmation != nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            }
        } else {
            guard response.error != nil,
                  response.image == nil,
                  response.activation == nil,
                  response.confirmation == nil,
                  response.inspection == nil else {
                throw CommandError.malformedResponse
            }
        }
        return response
    }

    private static func defaultSocketPath() -> String {
        DeviceBridgeAppSupport.runtimeSocketPath("screen-ota.sock")
    }

    private static func writeStdout(_ data: Data) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
    }

    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data("slashvibe-device-bridge ota: \(message)\n".utf8))
    }

    private static func exitCode(for error: CommandError) -> Int32 {
        switch error {
        case .usage:
            EX_USAGE
        case .connectionFailed, .unsafeSocketPath, .socketPathTooLong, .peerValidationFailed:
            EX_UNAVAILABLE
        case .requestEncodingFailed, .requestWriteFailed,
             .responseTimedOut, .responseTooLarge, .malformedResponse,
             .responseVersionMismatch, .responseIDMismatch:
            EX_PROTOCOL
        }
    }

    private static let usage = """
    usage: slashvibe-device-bridge ota <update|workflow-status|cancel-waiting|workflow-reconcile|reset-failed> [--socket-path <absolute-path>]
           slashvibe-device-bridge ota <status|inspect|preflight|install|reconcile> --target <p4|tx|rx>
             [--image <absolute-bin>] [--manifest <absolute-json>] [--assets <absolute-pack>]
             [--socket-path <absolute-path>]
           slashvibe-device-bridge ota txusb [--socket-path <absolute-path>]
           slashvibe-device-bridge ota status [--socket-path <absolute-path>]
           slashvibe-device-bridge ota inspect [--socket-path <absolute-path>]
           slashvibe-device-bridge ota restart [--socket-path <absolute-path>]
           slashvibe-device-bridge ota preflight --image <absolute-bin> [--assets <absolute-pack>] [--socket-path <absolute-path>]
           slashvibe-device-bridge ota install --image <absolute-bin> [--assets <absolute-pack>] [--socket-path <absolute-path>]
           slashvibe-device-bridge ota reconcile [--socket-path <absolute-path>]
    """
}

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
