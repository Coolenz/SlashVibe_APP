import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite(.serialized)
struct ScreenFirmwareUpdateControlServerTests {
    @Test
    func publishesOwnerOnlySocketAndServesOneBoundedRequest() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let calls = RequestCallRecorder()
        let server = fixture.makeServer { request in
            calls.record(request)
            return controlResponse(id: request.id)
        }

        try await server.start()
        try await server.start()

        #expect(posixMode(fixture.directory) == 0o700)
        #expect(posixMode(fixture.lockURL) == 0o600)
        #expect(posixMode(fixture.socketURL) == 0o600)

        let request = ScreenFirmwareUpdateControlRequest(
            id: UUID(),
            command: .status
        )
        let response = try send(request: request, to: fixture.socketURL)

        #expect(response == controlResponse(id: request.id))

        // The numeric and conditional fields of Hall calibration likewise reach the handler as is over a real socket.
        let hallRequests: [ScreenFirmwareUpdateControlRequest] = [
            .init(id: UUID(), command: .hallStart, hallValue: 30),
            .init(id: UUID(), command: .hallRange, hallValue: 20),
            .init(id: UUID(), command: .hallStream, hallValue: 1),
            .init(id: UUID(), command: .hallLED, hallValue: 1),
            .init(id: UUID(), command: .hallCapture, hallValue: 30),
            .init(id: UUID(), command: .hallLabel, hallCondition: .detachedOpen),
        ]
        for hallRequest in hallRequests {
            let hallResponse = try send(request: hallRequest, to: fixture.socketURL)
            #expect(hallResponse.ok && hallResponse.id == hallRequest.id)
        }
        #expect(calls.requests() == [request] + hallRequests)

        await server.stop()
        #expect(FileManager.default.fileExists(atPath: fixture.socketURL.path) == false)
    }

    @Test
    func largeHallCaptureReachesSlowReaderWithoutTruncation() async throws {
        let fixture = try ControlServerFixture(writeTimeout: 2)
        defer { fixture.remove() }
        let request = ScreenFirmwareUpdateControlRequest(id: UUID(), command: .hallStatus)
        var capture = WirelessHallCapture()
        capture.records = (0..<512).map { index in
            WirelessHallCaptureRecord(
                hostReceivedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                condition: .dockedClosed,
                observation: .init(
                    state: .ready, result: .ok, calibrated: true,
                    sampleValid: true, position: .closed,
                    remote: .init(
                        flags: 1116, normalizedMV: 2801, baselineMV: 2801, rangeMV: 90,
                        physicalMV: 2750, rawADC: 850, supplyMV: 3240,
                        sampleSequence: UInt8(truncatingIfNeeded: index),
                        deviceTimeMS: UInt32(index * 80), receivedMS: UInt32(index * 80), ageMS: 10
                    )
                )
            )
        }
        var snapshot = WirelessHallCalibrationSnapshot()
        snapshot.capture = capture
        let expected = ScreenFirmwareUpdateControlResponse(
            id: request.id, ok: true, snapshot: nil, hallSnapshot: snapshot
        )
        #expect(try JSONEncoder().encode(expected).count > 128 * 1024)
        let gate = ControlHandlerGate()
        let server = fixture.makeServer { _ in
            await gate.wait()
            return expected
        }
        try await server.start()
        let descriptor = try connect(to: fixture.socketURL)
        defer { Darwin.close(descriptor) }
        try writeLine(try JSONEncoder().encode(request), to: descriptor)
        await gate.waitUntilEntered()
        await gate.resume()
        // Let the response fill the socket buffer before draining it in small chunks.
        try await Task.sleep(for: .milliseconds(100))
        let responseData = try #require(try await readFragmentedLine(from: descriptor))
        let response = try JSONDecoder().decode(ScreenFirmwareUpdateControlResponse.self, from: responseData)

        #expect(response == expected)
        await server.stop()
    }

    @Test
    func secondOwnerCannotReplaceLiveSocketAndCanStartAfterRelease() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let first = fixture.makeServer { controlResponse(id: $0.id) }
        let second = fixture.makeServer { controlResponse(id: $0.id) }

        try await first.start()
        let socketIdentity = try fileIdentity(fixture.socketURL)
        await #expect(throws: ScreenFirmwareUpdateControlServerError.ownershipUnavailable) {
            try await second.start()
        }
        #expect(try fileIdentity(fixture.socketURL) == socketIdentity)

        let request = ScreenFirmwareUpdateControlRequest(id: UUID(), command: .status)
        #expect(try send(request: request, to: fixture.socketURL).id == request.id)

        await first.stop()
        try await second.start()
        #expect(try send(request: request, to: fixture.socketURL).id == request.id)
        await second.stop()
    }

    @Test
    func ownerReplacesStaleSocketOnlyAfterAcquiringLock() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(
            at: fixture.directory,
            withIntermediateDirectories: true
        )
        try makeStaleUnixSocket(at: fixture.socketURL)
        let server = fixture.makeServer { controlResponse(id: $0.id) }

        try await server.start()

        var status = stat()
        #expect(lstat(fixture.socketURL.path, &status) == 0)
        #expect(status.st_mode & S_IFMT == S_IFSOCK)
        await server.stop()
    }

    @Test
    func refusesToReplaceNonSocketPath() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(
            at: fixture.directory,
            withIntermediateDirectories: true
        )
        try Data("do-not-delete".utf8).write(to: fixture.socketURL)
        let server = fixture.makeServer { controlResponse(id: $0.id) }

        await #expect(throws: ScreenFirmwareUpdateControlServerError.unsafeSocketPath) {
            try await server.start()
        }
        #expect(try Data(contentsOf: fixture.socketURL) == Data("do-not-delete".utf8))
    }

    @Test
    func stopDoesNotRemoveAPathThatNoLongerNamesItsPublishedSocket() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let server = fixture.makeServer { controlResponse(id: $0.id) }
        try await server.start()

        #expect(unlink(fixture.socketURL.path) == 0)
        let replacement = Data("preserve-owner-path".utf8)
        try replacement.write(to: fixture.socketURL)

        await server.stop()

        #expect(try Data(contentsOf: fixture.socketURL) == replacement)
    }

    @Test
    func startupFailureDoesNotRemoveReplacementAndReleasesListenerAndOwnership() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let descriptorRecorder = ListenerDescriptorRecorder()
        let replacement = Data("preserve-replacement".utf8)
        let server = fixture.makeServer(
            configurePublishedSocket: { descriptor, path in
                descriptorRecorder.record(descriptor)
                guard unlink(path) == 0 else { return errno }
                do {
                    try replacement.write(to: URL(fileURLWithPath: path))
                    return EINVAL
                } catch {
                    return EIO
                }
            }
        ) { controlResponse(id: $0.id) }

        await #expect(throws: ScreenFirmwareUpdateControlServerError.socketPermissionFailed(EINVAL)) {
            try await server.start()
        }

        #expect(try Data(contentsOf: fixture.socketURL) == replacement)
        #expect(descriptorRecorder.wasClosed())

        try FileManager.default.removeItem(at: fixture.socketURL)
        let nextOwner = fixture.makeServer { controlResponse(id: $0.id) }
        try await nextOwner.start()
        await nextOwner.stop()
    }

    @Test
    func rejectsDifferentUIDBeforeDispatch() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let calls = RequestCallRecorder()
        let server = fixture.makeServer(
            allowedPeerUserID: geteuid() &+ 1
        ) { request in
            calls.record(request)
            return controlResponse(id: request.id)
        }

        try await server.start()
        let descriptor = try connect(to: fixture.socketURL)
        defer { Darwin.close(descriptor) }
        do {
            try writeLine(
                try JSONEncoder().encode(
                    ScreenFirmwareUpdateControlRequest(id: UUID(), command: .status)
                ),
                to: descriptor
            )
        } catch POSIXTestError.system(let code) {
            // The accepted socket may close before the peer's first write. That is the
            // expected fail-closed outcome; hostless XCTest does not inherit AppKit's
            // SIGPIPE handling, so assert the close rather than letting the runner die.
            guard code == EPIPE || code == ECONNRESET || code == ENOTCONN else {
                throw POSIXTestError.system(code)
            }
        }

        #expect(readLine(from: descriptor, timeout: 2.0) == nil)
        #expect(calls.requests().isEmpty)
        await server.stop()
    }

    @Test
    func invalidAndUnexpectedJSONFailClosedWithoutDispatch() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let calls = RequestCallRecorder()
        let server = fixture.makeServer { request in
            calls.record(request)
            return controlResponse(id: request.id)
        }
        try await server.start()

        for requestData in [
            Data("[]".utf8),
            Data("{\"version\":1,\"id\":\"bad\",\"command\":\"status\"}".utf8),
            Data("{\"version\":1,\"id\":\"00000000-0000-0000-0000-000000000001\",\"command\":\"status\",\"serialPath\":\"/dev/cu.fake\"}".utf8),
        ] {
            let response = try send(rawRequest: requestData, to: fixture.socketURL)
            #expect(response.ok == false)
            #expect(response.id == nil)
            #expect(response.error?.code == "invalid_request")
        }
        #expect(calls.requests().isEmpty)
        await server.stop()
    }

    @Test
    func oversizedAndSlowRequestsCloseWithoutDispatch() async throws {
        let fixture = try ControlServerFixture(
            maximumRequestBytes: 128,
            readTimeout: 0.05
        )
        defer { fixture.remove() }
        let calls = RequestCallRecorder()
        let server = fixture.makeServer { request in
            calls.record(request)
            return controlResponse(id: request.id)
        }
        try await server.start()

        let oversized = try connect(to: fixture.socketURL)
        try writeLine(Data(repeating: 0x41, count: 129), to: oversized)
        #expect(readLine(from: oversized, timeout: 2.0) == nil)
        Darwin.close(oversized)

        let slow = try connect(to: fixture.socketURL)
        try await Task.sleep(for: .milliseconds(100))
        #expect(readLine(from: slow, timeout: 2.0) == nil)
        Darwin.close(slow)

        #expect(calls.requests().isEmpty)
        await server.stop()
    }

    @Test
    func dripBytesCannotExtendTheAbsoluteReadDeadline() async throws {
        let fixture = try ControlServerFixture(readTimeout: 0.1)
        defer { fixture.remove() }
        let calls = RequestCallRecorder()
        let server = fixture.makeServer { request in
            calls.record(request)
            return controlResponse(id: request.id)
        }
        try await server.start()

        let descriptor = try connect(to: fixture.socketURL)
        defer { Darwin.close(descriptor) }
        var noSignal: Int32 = 1
        #expect(setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSignal,
            socklen_t(MemoryLayout<Int32>.size)
        ) == 0)

        let clock = ContinuousClock()
        let observationDeadline = clock.now.advanced(by: .milliseconds(400))
        var serverClosedConnection = false
        // wait-exempt: paces a one-byte drip every 20 ms across the server's read deadline until the peer closes or the window expires; the test asserts.
        while clock.now < observationDeadline {
            var byte: UInt8 = 0x41
            if Darwin.write(descriptor, &byte, 1) != 1 {
                serverClosedConnection = true
                break
            }
            var pollDescriptor = pollfd(
                fd: descriptor,
                events: Int16(POLLIN | POLLHUP),
                revents: 0
            )
            if poll(&pollDescriptor, 1, 0) > 0,
               pollDescriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                serverClosedConnection = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(serverClosedConnection)
        #expect(calls.requests().isEmpty)
        await server.stop()
    }

    @Test
    func unrepresentableSocketTimeoutsFailClosed() async throws {
        for timeout in [Double.infinity, Double.greatestFiniteMagnitude, Double.nan] {
            let readFixture = try ControlServerFixture(readTimeout: timeout)
            defer { readFixture.remove() }
            let readServer = readFixture.makeServer { controlResponse(id: $0.id) }
            await #expect(throws: ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                "read and write timeouts must be finite, positive, and representable"
            )) {
                try await readServer.start()
            }

            let writeFixture = try ControlServerFixture(writeTimeout: timeout)
            defer { writeFixture.remove() }
            let writeServer = writeFixture.makeServer { controlResponse(id: $0.id) }
            await #expect(throws: ScreenFirmwareUpdateControlServerError.invalidConfiguration(
                "read and write timeouts must be finite, positive, and representable"
            )) {
                try await writeServer.start()
            }
        }
    }

    @Test
    func acceptedSocketConfigurationFailureClosesWithoutDispatch() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let calls = RequestCallRecorder()
        let server = fixture.makeServer(
            configureAcceptedSocket: { _, _ in EINVAL }
        ) { request in
            calls.record(request)
            return controlResponse(id: request.id)
        }
        try await server.start()

        let descriptor = try connect(to: fixture.socketURL)
        defer { Darwin.close(descriptor) }
        do {
            try writeLine(
                try JSONEncoder().encode(
                    ScreenFirmwareUpdateControlRequest(id: UUID(), command: .status)
                ),
                to: descriptor
            )
        } catch POSIXTestError.system(let code) {
            // The accepted socket may close before the peer's first write. That is the
            // expected fail-closed outcome; hostless XCTest does not inherit AppKit's
            // SIGPIPE handling, so assert the close rather than letting the runner die.
            guard code == EPIPE || code == ECONNRESET || code == ENOTCONN else {
                throw POSIXTestError.system(code)
            }
        }

        #expect(readLine(from: descriptor, timeout: 2.0) == nil)
        #expect(calls.requests().isEmpty)
        await server.stop()
    }

    @Test
    func symlinkedControlDirectoryAndOwnerLockFailClosed() async throws {
        let directoryFixture = try ControlServerFixture()
        defer { directoryFixture.remove() }
        let symlinkTarget = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-ota-target-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: symlinkTarget) }
        try FileManager.default.createDirectory(at: symlinkTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: directoryFixture.directory,
            withDestinationURL: symlinkTarget
        )
        let directoryServer = directoryFixture.makeServer { controlResponse(id: $0.id) }

        await #expect(throws: (any Error).self) {
            try await directoryServer.start()
        }
        #expect(FileManager.default.fileExists(atPath: directoryFixture.socketURL.path) == false)

        let lockFixture = try ControlServerFixture()
        defer { lockFixture.remove() }
        try FileManager.default.createDirectory(
            at: lockFixture.directory,
            withIntermediateDirectories: true
        )
        let lockTarget = lockFixture.directory.appendingPathComponent("lock-target")
        try Data().write(to: lockTarget)
        try FileManager.default.createSymbolicLink(
            at: lockFixture.lockURL,
            withDestinationURL: lockTarget
        )
        let lockServer = lockFixture.makeServer { controlResponse(id: $0.id) }

        await #expect(throws: ScreenFirmwareUpdateControlServerError.lockOpenFailed(ELOOP)) {
            try await lockServer.start()
        }
        #expect(FileManager.default.fileExists(atPath: lockFixture.socketURL.path) == false)
    }

    @Test
    func stopClosesActiveConnectionAndRejectsRestartUntilCleanupFinishes() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        let gate = ControlHandlerGate()
        let server = fixture.makeServer { request in
            await gate.wait()
            return controlResponse(id: request.id)
        }
        try await server.start()
        let request = ScreenFirmwareUpdateControlRequest(id: UUID(), command: .status)
        let client = Task.detached {
            let descriptor = try connect(to: fixture.socketURL)
            defer { Darwin.close(descriptor) }
            try writeLine(try JSONEncoder().encode(request), to: descriptor)
            return readLine(from: descriptor, timeout: 1)
        }
        await gate.waitUntilEntered()

        let stop = Task { await server.stop() }
        while !(await server.isStoppingForTesting()) { await Task.yield() }
        await #expect(throws: ScreenFirmwareUpdateControlServerError.ownershipUnavailable) {
            try await server.start()
        }

        await gate.resume()
        await stop.value
        #expect(try await client.value == nil)

        try await server.start()
        #expect(try send(request: request, to: fixture.socketURL).id == request.id)
        await server.stop()
    }

    /// An idle drop releases ownership immediately; with an in-flight handler, the socket is still held after drop until the business terminal state.
    @Test
    func socketOwnershipIsReleasedOnlyAfterInFlightWorkFinishes() async throws {
        let fixture = try ControlServerFixture()
        defer { fixture.remove() }
        var idleServer: ScreenFirmwareUpdateControlServer? = fixture.makeServer {
            controlResponse(id: $0.id)
        }
        try await idleServer?.start()
        #expect(FileManager.default.fileExists(atPath: fixture.socketURL.path))

        let idleProbe = WeakServerProbe(server: idleServer)
        idleServer = nil
        try #require(await eventuallyHolds("the idle server deallocates and removes its socket") {
            idleProbe.server == nil
                && !FileManager.default.fileExists(atPath: fixture.socketURL.path)
        })

        let replacement = fixture.makeServer { controlResponse(id: $0.id) }
        try await replacement.start()
        let request = ScreenFirmwareUpdateControlRequest(id: UUID(), command: .status)
        #expect(try send(request: request, to: fixture.socketURL).id == request.id)
        await replacement.stop()

        let gate = ControlHandlerGate()
        var busyServer: ScreenFirmwareUpdateControlServer? = fixture.makeServer { request in
            await gate.wait()
            return controlResponse(id: request.id)
        }
        try await busyServer?.start()
        let client = Task.detached {
            let descriptor = try connect(to: fixture.socketURL)
            defer { Darwin.close(descriptor) }
            try writeLine(try JSONEncoder().encode(request), to: descriptor)
            return readLine(from: descriptor, timeout: 2)
        }
        await gate.waitUntilEntered()

        let busyProbe = WeakServerProbe(server: busyServer)
        busyServer = nil
        try #require(await eventuallyHolds { busyProbe.server == nil })

        let blocked = fixture.makeServer { controlResponse(id: $0.id) }
        await #expect(throws: ScreenFirmwareUpdateControlServerError.ownershipUnavailable) {
            try await blocked.start()
        }

        await gate.resume()
        _ = try await client.value
        try #require(await eventuallyHolds { !FileManager.default.fileExists(atPath: fixture.socketURL.path) })

        try await blocked.start()
        #expect(try send(request: request, to: fixture.socketURL).id == request.id)
        await blocked.stop()
    }
}

struct ControlServerFixture {
    let directory: URL
    let socketURL: URL
    let lockURL: URL
    let maximumRequestBytes: Int
    let readTimeout: TimeInterval
    let writeTimeout: TimeInterval

    init(
        maximumRequestBytes: Int = 64 * 1024,
        readTimeout: TimeInterval = 1,
        writeTimeout: TimeInterval = 1
    ) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-ota-\(UUID().uuidString.prefix(8))", isDirectory: true)
        socketURL = directory.appendingPathComponent("control.sock")
        lockURL = directory.appendingPathComponent("screen-ota.lock")
        self.maximumRequestBytes = maximumRequestBytes
        self.readTimeout = readTimeout
        self.writeTimeout = writeTimeout
    }

    func makeServer(
        allowedPeerUserID: uid_t = geteuid(),
        configureAcceptedSocket: ScreenFirmwareUpdateControlServer.AcceptedSocketConfigurator? = nil,
        configurePublishedSocket: ScreenFirmwareUpdateControlServer.PublishedSocketConfigurator? = nil,
        handler: @escaping ScreenFirmwareUpdateControlServer.RequestHandler
    ) -> ScreenFirmwareUpdateControlServer {
        let configuration = ScreenFirmwareUpdateControlServer.Configuration(
            socketURL: socketURL,
            lockURL: lockURL,
            maximumRequestBytes: maximumRequestBytes,
            maximumConcurrentConnections: 2,
            readTimeout: readTimeout,
            writeTimeout: writeTimeout
        )
        if let configureAcceptedSocket {
            return ScreenFirmwareUpdateControlServer(
                configuration: configuration,
                allowedPeerUserID: allowedPeerUserID,
                configureAcceptedSocket: configureAcceptedSocket,
                handler: handler
            )
        }
        if let configurePublishedSocket {
            return ScreenFirmwareUpdateControlServer(
                configuration: configuration,
                allowedPeerUserID: allowedPeerUserID,
                configurePublishedSocket: configurePublishedSocket,
                handler: handler
            )
        }
        return ScreenFirmwareUpdateControlServer(
            configuration: configuration,
            allowedPeerUserID: allowedPeerUserID,
            handler: handler
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class ListenerDescriptorRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32 = -1

    func record(_ descriptor: Int32) {
        lock.withLock { self.descriptor = descriptor }
    }

    func wasClosed() -> Bool {
        lock.withLock {
            guard descriptor >= 0 else { return false }
            errno = 0
            return fcntl(descriptor, F_GETFD) == -1 && errno == EBADF
        }
    }
}

private final class RequestCallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ScreenFirmwareUpdateControlRequest] = []

    func record(_ request: ScreenFirmwareUpdateControlRequest) {
        lock.withLock { recorded.append(request) }
    }

    func requests() -> [ScreenFirmwareUpdateControlRequest] {
        lock.withLock { recorded }
    }
}

/// A weak reference a wait's escaping closure can read; a weak local variable cannot be captured by it.
private final class WeakServerProbe: @unchecked Sendable {
    weak var server: ScreenFirmwareUpdateControlServer?

    init(server: ScreenFirmwareUpdateControlServer?) {
        self.server = server
    }
}

actor ControlHandlerGate {
    private var entered = false
    private var shouldBlock = true
    private var continuation: CheckedContinuation<Void, Never>?

    func wait(timeout: Duration = .seconds(5)) async {
        guard shouldBlock else { return }
        entered = true
        // An unbounded continuation hangs forever if resume() never arrives (the root cause of the intermittent suite hang).
        // Race it against a timeout Task: on expiry call the idempotent resume() so the wait is released automatically,
        // and the test then ends with an assertion failure instead of hanging the whole test runner.
        await withCheckedContinuation { cont in
            continuation = cont
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.resume()
            }
        }
    }

    func waitUntilEntered() async {
        while !entered { await Task.yield() }
    }

    func resume() {
        shouldBlock = false
        continuation?.resume()
        continuation = nil
    }
}

private func controlResponse(id: UUID) -> ScreenFirmwareUpdateControlResponse {
    ScreenFirmwareUpdateControlResponse(
        id: id,
        ok: true,
        snapshot: .idle
    )
}

private func send(
    request: ScreenFirmwareUpdateControlRequest,
    to socketURL: URL
) throws -> ScreenFirmwareUpdateControlResponse {
    try send(rawRequest: JSONEncoder().encode(request), to: socketURL)
}

private func send(
    rawRequest: Data,
    to socketURL: URL
) throws -> ScreenFirmwareUpdateControlResponse {
    let descriptor = try connect(to: socketURL)
    defer { Darwin.close(descriptor) }
    try writeLine(rawRequest, to: descriptor)
    let responseData = try #require(readLine(from: descriptor, timeout: 1))
    return try JSONDecoder().decode(ScreenFirmwareUpdateControlResponse.self, from: responseData)
}

private func connect(to socketURL: URL) throws -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw POSIXTestError.system(errno) }
    var noSignal: Int32 = 1
    guard setsockopt(
        descriptor,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &noSignal,
        socklen_t(MemoryLayout<Int32>.size)
    ) == 0 else {
        let code = errno
        Darwin.close(descriptor)
        throw POSIXTestError.system(code)
    }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
    guard socketURL.path.utf8.count < pathCapacity else {
        Darwin.close(descriptor)
        throw POSIXTestError.pathTooLong
    }
    _ = socketURL.path.withCString { source in
        strncpy(&address.sun_path.0, source, pathCapacity - 1)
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
    guard result == 0 else {
        let code = errno
        Darwin.close(descriptor)
        throw POSIXTestError.system(code)
    }
    return descriptor
}

private func writeLine(_ data: Data, to descriptor: Int32) throws {
    var framed = data
    framed.append(0x0A)
    let result = framed.withUnsafeBytes { bytes in
        Darwin.write(descriptor, bytes.baseAddress, bytes.count)
    }
    guard result == framed.count else { throw POSIXTestError.system(errno) }
}

private func readLine(from descriptor: Int32, timeout: TimeInterval) -> Data? {
    var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    guard poll(&pollDescriptor, 1, Int32(timeout * 1_000)) > 0 else { return nil }
    var result = Data()
    var byte: UInt8 = 0
    while Darwin.read(descriptor, &byte, 1) == 1 {
        if byte == 0x0A { return result }
        result.append(byte)
    }
    return nil
}

private func readFragmentedLine(from descriptor: Int32) async throws -> Data? {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    // wait-exempt: a slow socket reader: drains 1 KiB chunks with 1 ms pacing until a newline arrives.
    while ContinuousClock.now < deadline {
        var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pollDescriptor, 1, 100)
        if ready < 0 {
            if errno == EINTR { continue }
            throw POSIXTestError.system(errno)
        }
        if ready == 0 { continue }
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count == 0 { return nil }
        if count < 0 {
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
            throw POSIXTestError.system(errno)
        }
        result.append(contentsOf: buffer.prefix(count))
        if let newline = result.firstIndex(of: 0x0A) {
            return Data(result.prefix(upTo: newline))
        }
        try await Task.sleep(for: .milliseconds(1))
    }
    throw POSIXTestError.system(ETIMEDOUT)
}

private func posixMode(_ url: URL) -> Int {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

private func fileIdentity(_ url: URL) throws -> UInt64 {
    var status = stat()
    guard lstat(url.path, &status) == 0 else { throw POSIXTestError.system(errno) }
    return status.st_ino
}

private func makeStaleUnixSocket(at url: URL) throws {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw POSIXTestError.system(errno) }
    defer { Darwin.close(descriptor) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard url.path.utf8.count < capacity else { throw POSIXTestError.pathTooLong }
    _ = url.path.withCString { strncpy(&address.sun_path.0, $0, capacity - 1) }
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else { throw POSIXTestError.system(errno) }
}

private enum POSIXTestError: Error {
    case pathTooLong
    case system(Int32)
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
