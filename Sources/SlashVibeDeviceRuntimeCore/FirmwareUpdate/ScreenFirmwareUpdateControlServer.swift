import Darwin
import SlashVibeDeviceProtocols
import Foundation
import SlashVibeDomain

public protocol ScreenFirmwareUpdateControlLifecycle: Sendable {
    func start() async throws
    func stop() async
}

public enum ScreenFirmwareUpdateControlServerError: Error, Sendable, Equatable, LocalizedError {
    case invalidConfiguration(String)
    case ownershipUnavailable
    case directoryPreparationFailed(Int32)
    case lockOpenFailed(Int32)
    case lockPermissionFailed(Int32)
    case lockAcquireFailed(Int32)
    case socketCreationFailed(Int32)
    case socketPathTooLong
    case unsafeSocketPath
    case socketBindFailed(Int32)
    case socketPermissionFailed(Int32)
    case socketListenFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let detail):
            "Invalid Screen OTA control configuration: \(detail)"
        case .ownershipUnavailable:
            "Another SlashVibe process owns Screen OTA control."
        case .directoryPreparationFailed(let code):
            "Cannot prepare the Screen OTA control directory (errno \(code))."
        case .lockOpenFailed(let code):
            "Cannot open the Screen OTA owner lock (errno \(code))."
        case .lockPermissionFailed(let code):
            "Cannot protect the Screen OTA owner lock (errno \(code))."
        case .lockAcquireFailed(let code):
            "Cannot acquire the Screen OTA owner lock (errno \(code))."
        case .socketCreationFailed(let code):
            "Cannot create the Screen OTA control socket (errno \(code))."
        case .socketPathTooLong:
            "The Screen OTA control socket path is too long."
        case .unsafeSocketPath:
            "The existing Screen OTA control socket path is not an owner-owned socket."
        case .socketBindFailed(let code):
            "Cannot bind the Screen OTA control socket (errno \(code))."
        case .socketPermissionFailed(let code):
            "Cannot protect the Screen OTA control socket (errno \(code))."
        case .socketListenFailed(let code):
            "Cannot listen on the Screen OTA control socket (errno \(code))."
        }
    }
}

public actor ScreenFirmwareUpdateControlServer: ScreenFirmwareUpdateControlLifecycle {
    private static let maximumSocketTimeout = TimeInterval(Int64.max / 1_000_000)

    public struct Configuration: Sendable, Equatable {
        public let socketURL: URL
        public let lockURL: URL
        public let maximumRequestBytes: Int
        public let maximumConcurrentConnections: Int
        public let readTimeout: TimeInterval
        public let writeTimeout: TimeInterval

        public init(
            socketURL: URL,
            lockURL: URL,
            maximumRequestBytes: Int = 64 * 1024,
            maximumConcurrentConnections: Int = 4,
            readTimeout: TimeInterval = 5,
            writeTimeout: TimeInterval = 30
        ) {
            self.socketURL = socketURL
            self.lockURL = lockURL
            self.maximumRequestBytes = maximumRequestBytes
            self.maximumConcurrentConnections = maximumConcurrentConnections
            self.readTimeout = readTimeout
            self.writeTimeout = writeTimeout
        }
    }

    public typealias RequestHandler = @Sendable (
        ScreenFirmwareUpdateControlRequest
    ) async -> ScreenFirmwareUpdateControlResponse
    public typealias RequestProcessor = @Sendable (Data) async -> Data
    typealias AcceptedSocketConfigurator = @Sendable (Int32, Configuration) -> Int32?
    typealias PublishedSocketConfigurator = @Sendable (Int32, String) -> Int32?

    private let configuration: Configuration
    private let fileManager: FileManager
    private let ownerUserID: uid_t
    private let allowedPeerUserID: uid_t
    private let requestProcessor: RequestProcessor
    private let configureAcceptedSocket: AcceptedSocketConfigurator
    private let configurePublishedSocket: PublishedSocketConfigurator

    private var runtime: ScreenFirmwareUpdateControlRuntime?
    private var listenFD: Int32 = -1
    private var lifecycleEpoch: UInt64 = 0
    private var isStopping = false
    private var acceptTask: Task<Void, Never>?
    private var connectionTasks: [UUID: Task<Void, Never>] = [:]
    private var connectionFDs: [UUID: Int32] = [:]

    public init(
        configuration: Configuration,
        fileManager: FileManager = .default,
        allowedPeerUserID: uid_t = geteuid(),
        handler: @escaping RequestHandler
    ) {
        self.configuration = configuration
        self.fileManager = fileManager
        ownerUserID = geteuid()
        self.allowedPeerUserID = allowedPeerUserID
        configureAcceptedSocket = Self.defaultConfigureAcceptedSocket
        configurePublishedSocket = Self.defaultConfigurePublishedSocket
        requestProcessor = Self.otaProcessor(handler: handler)
    }

    init(
        configuration: Configuration,
        fileManager: FileManager = .default,
        allowedPeerUserID: uid_t = geteuid(),
        configureAcceptedSocket: @escaping AcceptedSocketConfigurator,
        handler: @escaping RequestHandler
    ) {
        self.configuration = configuration
        self.fileManager = fileManager
        ownerUserID = geteuid()
        self.allowedPeerUserID = allowedPeerUserID
        self.configureAcceptedSocket = configureAcceptedSocket
        configurePublishedSocket = Self.defaultConfigurePublishedSocket
        requestProcessor = Self.otaProcessor(handler: handler)
    }

    init(
        configuration: Configuration,
        fileManager: FileManager = .default,
        allowedPeerUserID: uid_t = geteuid(),
        configurePublishedSocket: @escaping PublishedSocketConfigurator,
        handler: @escaping RequestHandler
    ) {
        self.configuration = configuration
        self.fileManager = fileManager
        ownerUserID = geteuid()
        self.allowedPeerUserID = allowedPeerUserID
        configureAcceptedSocket = Self.defaultConfigureAcceptedSocket
        self.configurePublishedSocket = configurePublishedSocket
        requestProcessor = Self.otaProcessor(handler: handler)
    }

    public init(
        configuration: Configuration,
        fileManager: FileManager = .default,
        allowedPeerUserID: uid_t = geteuid(),
        requestProcessor: @escaping RequestProcessor
    ) {
        self.configuration = configuration
        self.fileManager = fileManager
        ownerUserID = geteuid()
        self.allowedPeerUserID = allowedPeerUserID
        configureAcceptedSocket = Self.defaultConfigureAcceptedSocket
        configurePublishedSocket = Self.defaultConfigurePublishedSocket
        self.requestProcessor = requestProcessor
    }

    deinit {
        acceptTask?.cancel()
        for task in connectionTasks.values { task.cancel() }
        for fd in connectionFDs.values { _ = shutdown(fd, SHUT_RDWR) }
    }

    public func start() throws {
        guard !isStopping else {
            throw ScreenFirmwareUpdateControlServerError.ownershipUnavailable
        }
        guard listenFD < 0 else { return }
        lifecycleEpoch &+= 1
        let epoch = lifecycleEpoch
        try validateConfiguration()
        let ownerLease = try acquireOwnerLock()

        do {
            let publishedSocket = try makeListeningSocket()
            let descriptor = publishedSocket.descriptor
            let runtime = ScreenFirmwareUpdateControlRuntime(
                listenFD: descriptor,
                socketURL: configuration.socketURL,
                socketIdentity: publishedSocket.identity,
                ownerLease: ownerLease
            )
            self.runtime = runtime
            listenFD = descriptor
            acceptTask = Task.detached(priority: .background) { [weak self, runtime] in
                defer { withExtendedLifetime(runtime) {} }
                while !Task.isCancelled {
                    guard self != nil else { return }
                    let accepted = accept(descriptor, nil, nil)
                    if accepted >= 0 {
                        await self?.acceptConnection(
                            accepted,
                            listener: descriptor,
                            epoch: epoch,
                            runtime: runtime
                        )
                        continue
                    }
                    if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                        try? await Task.sleep(for: .milliseconds(20))
                        continue
                    }
                    return
                }
            }
        } catch {
            ownerLease.release()
            throw error
        }
    }

    public func stop() async {
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        lifecycleEpoch &+= 1
        let taskToStop = acceptTask
        taskToStop?.cancel()
        acceptTask = nil
        await taskToStop?.value

        let tasks = Array(connectionTasks.values)
        let descriptors = Array(connectionFDs.values)
        for descriptor in descriptors { _ = shutdown(descriptor, SHUT_RDWR) }
        for task in tasks {
            await task.value
        }
        connectionTasks.removeAll(keepingCapacity: true)
        connectionFDs.removeAll(keepingCapacity: true)

        let runtimeToRelease = runtime
        runtime = nil
        listenFD = -1
        runtimeToRelease?.release()
    }

    func isStoppingForTesting() -> Bool {
        isStopping
    }

    private func validateConfiguration() throws {
        guard configuration.maximumRequestBytes > 0 else {
            throw ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                "maximumRequestBytes must be positive"
            )
        }
        guard configuration.maximumConcurrentConnections > 0 else {
            throw ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                "maximumConcurrentConnections must be positive"
            )
        }
        guard configuration.readTimeout.isFinite,
              configuration.writeTimeout.isFinite,
              configuration.readTimeout > 0,
              configuration.writeTimeout > 0,
              configuration.readTimeout <= Self.maximumSocketTimeout,
              configuration.writeTimeout <= Self.maximumSocketTimeout else {
            throw ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                "read and write timeouts must be finite, positive, and representable"
            )
        }
        guard configuration.socketURL.deletingLastPathComponent()
            == configuration.lockURL.deletingLastPathComponent() else {
            throw ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                "socket and lock must share one protected parent directory"
            )
        }
    }

    private func acquireOwnerLock() throws -> POSIXExclusiveFileLease {
        do {
            return try POSIXExclusiveFileLease.acquire(
                lockURL: configuration.lockURL,
                fileManager: fileManager,
                ownerUserID: ownerUserID
            )
        } catch let error as POSIXExclusiveFileLeaseError {
            switch error {
            case .directoryPreparationFailed(let code):
                throw ScreenFirmwareUpdateControlServerError.directoryPreparationFailed(code)
            case .invalidDirectory:
                throw ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                    "control directory must be an owner-only directory owned by the current user"
                )
            case .lockOpenFailed(let code):
                throw ScreenFirmwareUpdateControlServerError.lockOpenFailed(code)
            case .lockPermissionFailed(let code):
                throw ScreenFirmwareUpdateControlServerError.lockPermissionFailed(code)
            case .invalidLockFile:
                throw ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                    "owner lock must be an owner-only regular file owned by the current user"
                )
            case .ownershipUnavailable:
                throw ScreenFirmwareUpdateControlServerError.ownershipUnavailable
            case .lockAcquireFailed(let code):
                throw ScreenFirmwareUpdateControlServerError.lockAcquireFailed(code)
            }
        }
    }

    private func makeListeningSocket() throws -> PublishedControlSocket {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ScreenFirmwareUpdateControlServerError.socketCreationFailed(errno)
        }

        var publishedIdentity: PublishedSocketIdentity?
        do {
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let path = configuration.socketURL.path
            let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
            guard path.utf8.count < pathCapacity else {
                throw ScreenFirmwareUpdateControlServerError.socketPathTooLong
            }

            try removeStaleSocketIfPresent(at: path)
            _ = path.withCString { source in
                strncpy(&address.sun_path.0, source, pathCapacity - 1)
            }
            let bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0 else {
                throw ScreenFirmwareUpdateControlServerError.socketBindFailed(errno)
            }
            var publishedStatus = stat()
            guard lstat(path, &publishedStatus) == 0,
                  publishedStatus.st_uid == ownerUserID,
                  publishedStatus.st_mode & S_IFMT == S_IFSOCK else {
                throw ScreenFirmwareUpdateControlServerError.unsafeSocketPath
            }
            let identity = PublishedSocketIdentity(
                device: publishedStatus.st_dev,
                inode: publishedStatus.st_ino
            )
            publishedIdentity = identity
            if let code = configurePublishedSocket(descriptor, path) {
                throw ScreenFirmwareUpdateControlServerError.socketPermissionFailed(code)
            }
            guard chmod(path, 0o600) == 0 else {
                throw ScreenFirmwareUpdateControlServerError.socketPermissionFailed(errno)
            }
            guard listen(descriptor, Int32(configuration.maximumConcurrentConnections)) == 0 else {
                throw ScreenFirmwareUpdateControlServerError.socketListenFailed(errno)
            }
            let flags = fcntl(descriptor, F_GETFL, 0)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw ScreenFirmwareUpdateControlServerError.socketListenFailed(errno)
            }
            guard identity.isStillPublished(at: path) else {
                throw ScreenFirmwareUpdateControlServerError.unsafeSocketPath
            }
            return PublishedControlSocket(
                descriptor: descriptor,
                identity: identity
            )
        } catch {
            Darwin.close(descriptor)
            publishedIdentity?.unlinkIfStillPublished(at: configuration.socketURL.path)
            throw error
        }
    }

    private func removeStaleSocketIfPresent(at path: String) throws {
        var status = stat()
        if lstat(path, &status) == 0 {
            guard status.st_uid == ownerUserID,
                  status.st_mode & S_IFMT == S_IFSOCK else {
                throw ScreenFirmwareUpdateControlServerError.unsafeSocketPath
            }
            guard unlink(path) == 0 else {
                throw ScreenFirmwareUpdateControlServerError.socketBindFailed(errno)
            }
            return
        }
        guard errno == ENOENT else {
            throw ScreenFirmwareUpdateControlServerError.socketBindFailed(errno)
        }
    }

    private func acceptConnection(
        _ descriptor: Int32,
        listener: Int32,
        epoch: UInt64,
        runtime: ScreenFirmwareUpdateControlRuntime
    ) {
        guard epoch == lifecycleEpoch,
              listener == listenFD,
              self.runtime === runtime else {
            Darwin.close(descriptor)
            return
        }
        guard connectionTasks.count < configuration.maximumConcurrentConnections else {
            Darwin.close(descriptor)
            return
        }
        guard Self.peerUserID(descriptor) == allowedPeerUserID else {
            Darwin.close(descriptor)
            return
        }

        if configureAcceptedSocket(descriptor, configuration) != nil {
            Darwin.close(descriptor)
            return
        }

        let id = UUID()
        connectionFDs[id] = descriptor
        let maximumRequestBytes = configuration.maximumRequestBytes
        let readTimeout = configuration.readTimeout
        let requestProcessor = requestProcessor
        connectionTasks[id] = Task.detached(priority: .background) { [weak self, runtime] in
            defer {
                Darwin.close(descriptor)
                withExtendedLifetime(runtime) {}
            }
            let requestData = Self.readRequest(
                descriptor: descriptor,
                maximumBytes: maximumRequestBytes,
                timeout: readTimeout
            )
            if let requestData {
                var response = await requestProcessor(requestData)
                if response.last != 0x0A { response.append(0x0A) }
                _ = Self.writeAll(response, descriptor: descriptor)
            }
            await self?.finishConnection(id: id, descriptor: descriptor)
        }
    }

    private func finishConnection(id: UUID, descriptor: Int32) {
        connectionTasks.removeValue(forKey: id)
        guard connectionFDs[id] == descriptor else { return }
        connectionFDs.removeValue(forKey: id)
    }

    private nonisolated static func peerUserID(_ descriptor: Int32) -> uid_t? {
        var userID: uid_t = 0
        var groupID: gid_t = 0
        guard getpeereid(descriptor, &userID, &groupID) == 0 else { return nil }
        return userID
    }

    private nonisolated static func defaultConfigureAcceptedSocket(
        _ descriptor: Int32,
        _ configuration: Configuration
    ) -> Int32? {
        // Darwin inherits the listener's nonblocking flag. Accepted connections
        // use socket timeouts so backpressure waits instead of truncating a reply.
        let flags = fcntl(descriptor, F_GETFL, 0)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
            return errno
        }
        var enabled: Int32 = 1
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &enabled,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0 else { return errno }
        guard configureTimeout(
            descriptor,
            option: SO_RCVTIMEO,
            seconds: configuration.readTimeout
        ) else { return errno }
        guard configureTimeout(
            descriptor,
            option: SO_SNDTIMEO,
            seconds: configuration.writeTimeout
        ) else { return errno }
        return nil
    }

    private nonisolated static func defaultConfigurePublishedSocket(
        _ descriptor: Int32,
        _ path: String
    ) -> Int32? {
        nil
    }

    private nonisolated static func configureTimeout(
        _ descriptor: Int32,
        option: Int32,
        seconds: TimeInterval
    ) -> Bool {
        let wholeSeconds = floor(seconds)
        var timeout = timeval(
            tv_sec: Int(wholeSeconds),
            tv_usec: Int32((seconds - wholeSeconds) * 1_000_000)
        )
        return setsockopt(
            descriptor,
            SOL_SOCKET,
            option,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        ) == 0
    }

    private nonisolated static func readRequest(
        descriptor: Int32,
        maximumBytes: Int,
        timeout: TimeInterval
    ) -> Data? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: min(maximumBytes + 1, 4_096))
        while request.count <= maximumBytes {
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero,
                  configureTimeout(
                    descriptor,
                    option: SO_RCVTIMEO,
                    seconds: max(timeInterval(remaining), 0.000_001)
                  ) else {
                return nil
            }
            let readCount = Darwin.read(descriptor, &buffer, buffer.count)
            if readCount > 0 {
                request.append(contentsOf: buffer.prefix(readCount))
                if let newline = request.firstIndex(of: 0x0A) {
                    guard newline <= maximumBytes,
                          request.suffix(from: request.index(after: newline)).isEmpty else {
                        return nil
                    }
                    return Data(request.prefix(upTo: newline))
                }
                continue
            }
            if readCount == 0 { return nil }
            if errno == EINTR { continue }
            return nil
        }
        return nil
    }

    private nonisolated static func timeInterval(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds)
            + TimeInterval(components.attoseconds) / 1_000_000_000_000_000_000
    }

    private nonisolated static func writeAll(
        _ data: Data,
        descriptor: Int32
    ) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(
                    descriptor,
                    base.advanced(by: offset),
                    bytes.count - offset
                )
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private nonisolated static func decodeRequest(
        _ data: Data
    ) throws -> ScreenFirmwareUpdateControlRequest {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ScreenFirmwareUpdateControlWireError.requestMustBeObject
        }
        let allowedKeys: Set<String> = [
            "version", "id", "command", "path", "assetsPath", "target", "manifestPath",
            "hallValue", "hallCondition"
        ]
        let unexpectedKeys = Set(object.keys).subtracting(allowedKeys)
        guard unexpectedKeys.isEmpty else {
            throw ScreenFirmwareUpdateControlWireError.unexpectedFields(
                unexpectedKeys.sorted()
            )
        }
        do {
            return try JSONDecoder().decode(
                ScreenFirmwareUpdateControlRequest.self,
                from: data
            )
        } catch {
            throw ScreenFirmwareUpdateControlWireError.invalidRequest
        }
    }

    private nonisolated static func otaProcessor(
        handler: @escaping RequestHandler
    ) -> RequestProcessor {
        { data in
            let response: ScreenFirmwareUpdateControlResponse
            do {
                response = await handler(try decodeRequest(data))
            } catch {
                response = ScreenFirmwareUpdateControlResponse(
                    id: nil,
                    ok: false,
                    snapshot: nil,
                    error: ScreenFirmwareUpdateControlError(
                        code: "invalid_request",
                        message: error.localizedDescription
                    )
                )
            }
            return (try? JSONEncoder().encode(response)) ?? Data()
        }
    }
}

private struct PublishedControlSocket {
    let descriptor: Int32
    let identity: PublishedSocketIdentity
}

private struct PublishedSocketIdentity: Sendable {
    let device: dev_t
    let inode: ino_t

    func isStillPublished(at path: String) -> Bool {
        var status = stat()
        return lstat(path, &status) == 0
            && status.st_mode & S_IFMT == S_IFSOCK
            && status.st_dev == device
            && status.st_ino == inode
    }

    func unlinkIfStillPublished(at path: String) {
        guard isStillPublished(at: path) else { return }
        _ = unlink(path)
    }
}

private final class ScreenFirmwareUpdateControlRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private let socketURL: URL
    private let socketIdentity: PublishedSocketIdentity
    private var listenFD: Int32
    private var ownerLease: POSIXExclusiveFileLease?

    init(
        listenFD: Int32,
        socketURL: URL,
        socketIdentity: PublishedSocketIdentity,
        ownerLease: POSIXExclusiveFileLease
    ) {
        self.listenFD = listenFD
        self.socketURL = socketURL
        self.socketIdentity = socketIdentity
        self.ownerLease = ownerLease
    }

    func release() {
        let resources = lock.withLock { () -> (Int32, POSIXExclusiveFileLease?) in
            let resources = (listenFD, ownerLease)
            listenFD = -1
            ownerLease = nil
            return resources
        }
        guard resources.0 >= 0 || resources.1 != nil else { return }
        if resources.0 >= 0 {
            Darwin.close(resources.0)
        }
        socketIdentity.unlinkIfStillPublished(at: socketURL.path)
        resources.1?.release()
    }

    deinit {
        release()
    }
}

private enum ScreenFirmwareUpdateControlWireError: Error, LocalizedError {
    case requestMustBeObject
    case unexpectedFields([String])
    case invalidRequest

    var errorDescription: String? {
        switch self {
        case .requestMustBeObject:
            "Screen OTA control request must be a JSON object."
        case .unexpectedFields(let fields):
            "Screen OTA control request contains unexpected fields: \(fields.joined(separator: ", "))."
        case .invalidRequest:
            "Screen OTA control request is invalid."
        }
    }
}
