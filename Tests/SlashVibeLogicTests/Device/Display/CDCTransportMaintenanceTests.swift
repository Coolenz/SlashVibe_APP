import Darwin
import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceProtocols
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct CDCTransportMaintenanceTests {
    @Test
    func reservationReusesConnectionFencesRuntimeAndStartsNewGenerationOnRelease() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)

        await transport.start()
        try await establishRuntimeBinding(states: states)
        let session = try await transport.acquireFirmwareUpdateSession()
        try await session.send(maintenanceRequest(.screenBegin, argument: 16))

        #expect(connection.openCount == 1)
        #expect(connection.closeCount == 0)
        await #expect(throws: CDCTransportError.runtimeSuspended) {
            try await transport.sendInputCommand(.pressPrimary)
        }
        try await screenLinkEventually { states.contains(phase: .degraded, generation: 2) }

        let binds = connection.bodies(at: .deviceBusiness).count
        await session.release()
        try await screenLinkEventually { connection.bodies(at: .deviceBusiness).count > binds }
        try await screenLinkEventually { states.contains(phase: .connecting, generation: 3) }
        try await screenLinkEventually { states.contains(phase: .ready, generation: 3) }

        await transport.stop()
    }

    @Test
    func queuedRuntimeWriteIsFencedWhenMaintenanceCancelsInFlightWriter() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let runtimeWrites = MaintenanceArrivalCounter(target: 2)
        transport.installTestPauseHandler { point in
            guard point == .beforeRuntimeWrite else { return }
            await runtimeWrites.arrive()
        }
        await transport.start()
        try await establishRuntimeBinding(states: states)

        connection.suspendNextWrite()
        let inFlight = Task { try await transport.sendInputCommand(.pressPrimary) }
        try await connection.waitUntilWriteIsSuspended()
        let queued = Task { try await transport.sendInputCommand(.pressSecondary) }
        try await runtimeWrites.waitForTarget()
        let acquisition = Task { try await transport.acquireFirmwareUpdateSession() }

        let session = try await acquisition.value
        await #expect(throws: CancellationError.self) { try await inFlight.value }
        await #expect(throws: CDCTransportError.staleWrite) { try await queued.value }
        await connection.resumeSuspendedWrite()

        try await screenLinkEventually { states.contains(phase: .degraded, generation: 2) }
        #expect(connection.closeCount == 0)
        await session.release()
        await transport.stop()
    }

    @Test
    func maintenanceOverflowTerminatesOldSessionAndReconnectsAsRuntime() async throws {
        let first = CDCConnectionDouble()
        let second = CDCConnectionDouble()
        let transport = makeTransport(factory: CDCConnectionFactory([first, second]))
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        try await establishRuntimeBinding(states: states)
        let session = try await transport.acquireFirmwareUpdateSession()

        for index in 0..<255 {
            first.send(.debug, Data("SVOTA:PROGRESS \(index)".utf8))
        }
        let overflowLine = "SVBIN:ACK overflow"
        first.send(.debug, Data(overflowLine.utf8))
        try await screenLinkEventually { second.openCount == 1 }

        #expect(transport.maintenancePublicationFailureCount == 1)
        #expect(first.closeCount == 1)
        #expect(second.openCount == 1)
        await #expect(throws: CDCTransportError.maintenanceSessionReleased) {
            try await session.send(maintenanceRequest(.screenStatus, sequence: 3))
        }

        var receivedLines: [String] = []
        for await event in session.events {
            if case .line(let line) = event {
                receivedLines.append(line)
            }
        }
        #expect(receivedLines.count == 255)
        #expect(!receivedLines.contains(overflowLine))

        try await screenLinkEventually { states.contains(phase: .ready, generation: 3) }
        let requests = second.controlRequests().count
        await session.release()
        // wait-exempt: a quiet period: releasing an already-terminated session sends no control requests for 40 ms.
        for _ in 0..<40 where second.controlRequests().count == requests {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(second.controlRequests().count == requests)
        await transport.stop()
    }

    @Test
    func maintenanceOpenFailureRetriesExactRouteAndRecovers() async throws {
        let first = CDCConnectionDouble()
        let failed = CDCConnectionDouble(openError: MaintenanceTestError.openFailed)
        let recovered = CDCConnectionDouble()
        let transport = makeTransport(
            factory: CDCConnectionFactory([first, failed, recovered]))
        await transport.start()
        let session = try await transport.acquireFirmwareUpdateSession()
        let events = MaintenanceEventRecorder(stream: session.events)

        first.finish()
        try await screenLinkEventually { failed.openCount == 1 }
        try await screenLinkEventually { recovered.openCount == 1 }
        try await screenLinkEventually { events.connectedCount == 2 }

        #expect(failed.closeCount == 1)
        #expect(recovered.controlRequests().isEmpty)
        let abort = try maintenanceRequest(.screenAbort, sequence: 4)
        await #expect(throws: CDCTransportError.staleWrite) { try await session.send(abort) }
        let status = try maintenanceRequest(.screenStatus, sequence: 5)
        try await session.send(status)
        #expect(recovered.bodies(at: .maintenance) == [status.encoded()])
        await session.release()
        await transport.stop()
    }

    @Test
    func delayedMaintenanceOpenCannotEnterRestartedLifecycle() async throws {
        let first = CDCConnectionDouble()
        let delayedOpen = MaintenanceOneShotBarrier()
        let delayed = CDCConnectionDouble(beforeOpen: { await delayedOpen.pause() })
        let restarted = CDCConnectionDouble()
        let transport = makeTransport(
            factory: CDCConnectionFactory([first, delayed, restarted]))
        await transport.start()
        let session = try await transport.acquireFirmwareUpdateSession()

        first.finish()
        try await screenLinkEventually { await delayedOpen.hasEntered }
        await transport.stop()
        await transport.start()
        try await screenLinkEventually { restarted.controlRequests().count > 0 }

        await delayedOpen.release()
        try await screenLinkEventually { delayed.closeCount == 1 }
        #expect(delayed.controlRequests().isEmpty)
        #expect(delayed.bodies(at: .deviceBusiness).isEmpty)
        await #expect(throws: CDCTransportError.maintenanceSessionReleased) {
            try await session.send(maintenanceRequest(.screenStatus, sequence: 3))
        }
        await transport.stop()
    }

    @Test
    func stopDefersLeaseReleaseUntilDelayedMaintenanceOpenIsClosed() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("slashvibe-maintenance-delayed-open-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/dev/test-slashvibe-screen"
        let firstCalls = MaintenanceRealFDCalls()
        let delayedCalls = MaintenanceRealFDCalls()
        let restartedCalls = MaintenanceRealFDCalls()
        let first = POSIXCDCConnection(
            path: path,
            systemCalls: firstCalls.systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )
        let delayedOpen = MaintenanceOneShotBarrier()
        let delayed = MaintenanceDelayedOwnershipConnection(
            connection: POSIXCDCConnection(
                path: path,
                systemCalls: delayedCalls.systemCalls,
                startsReadLoop: false,
                ownershipLeaseDirectory: directory
            ),
            beforeOpen: { await delayedOpen.pause() }
        )
        let restarted = POSIXCDCConnection(
            path: path,
            systemCalls: restartedCalls.systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )
        let factory = MaintenanceAnyConnectionFactory([first, delayed, restarted])
        let transport = CDCTransport(
            serialPath: path,
            discoverPaths: { [path] },
            makeConnection: { _ in factory.next() }
        )
        await transport.start()
        _ = try await transport.acquireFirmwareUpdateSession()

        await first.close()
        try await screenLinkEventually { await delayedOpen.hasEntered }
        await transport.stop()
        await transport.start()

        #expect(restartedCalls.openCount == 0)
        expectMaintenanceLeaseIsHeld(path: path, directory: directory)
        await delayedOpen.release()
        try await screenLinkEventually {
            delayedCalls.openCount == 1 && delayedCalls.closeCount == 1
        }

        let replacement = try POSIXCDCPortOwnershipLease.acquire(
            portPath: path,
            lockDirectory: directory
        )
        replacement.release()
        await transport.stop()
    }

    @Test
    func decodedRuntimeLineCannotCrossIntoMaintenanceGeneration() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let dispatchBarrier = MaintenanceOneShotBarrier()
        transport.installTestPauseHandler { point in
            guard point == .beforeDecodedLineHandling else { return }
            await dispatchBarrier.pause()
        }
        await transport.start()
        try await establishRuntimeBinding(states: states)

        connection.send(.debug, Data("SVOTA:OLD".utf8))
        try await screenLinkEventually { await dispatchBarrier.hasEntered }
        let session = try await transport.acquireFirmwareUpdateSession()
        let events = MaintenanceEventRecorder(stream: session.events)
        await dispatchBarrier.release()

        #expect(events.lines.isEmpty)
        connection.send(.debug, Data("SVOTA:CURRENT".utf8))
        try await screenLinkEventually { events.lines == ["SVOTA:CURRENT"] }
        await session.release()
        await transport.stop()
    }

    @Test
    func maintenanceWaitsForExactReservedPathAndRejectsSecondOwner() async throws {
        let expectedPath = "/dev/test-slashvibe-screen"
        let first = CDCConnectionDouble()
        let second = CDCConnectionDouble()
        let factory = CDCConnectionFactory([first, second])
        let discovery = MaintenancePathDiscovery([expectedPath])
        let transport = CDCTransport(
            discoverPaths: { discovery.paths },
            makeConnection: { _ in factory.next() }
        )
        await transport.start()
        let session = try await transport.acquireFirmwareUpdateSession()
        let events = MaintenanceEventRecorder(stream: session.events)

        await #expect(throws: CDCTransportError.maintenanceSessionBusy) {
            _ = try await transport.acquireFirmwareUpdateSession()
        }
        discovery.set(["/dev/test-unrelated"])
        first.finish()
        try #require(await eventuallyHolds { events.disconnectedCount >= 2 })
        #expect(second.openCount == 0)

        discovery.set([expectedPath])
        try await screenLinkEventually { second.openCount == 1 }
        await session.release()
        await #expect(throws: CDCTransportError.maintenanceSessionReleased) {
            try await session.send(maintenanceRequest(.screenStatus, sequence: 3))
        }
        await transport.stop()
    }

    @Test
    func stopInvalidatesReservationAndPreventsLateReleaseFromRestartingRuntime() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        try await establishRuntimeBinding(states: states)
        let session = try await transport.acquireFirmwareUpdateSession()
        let requests = connection.controlRequests().count

        await transport.stop()
        await session.release()
        // wait-exempt: a quiet period: late session release after stop sends no control requests or closes for 40 ms.
        for _ in 0..<40 where connection.closeCount == 1 && connection.controlRequests().count == requests {
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(connection.closeCount == 1)
        #expect(connection.controlRequests().count == requests)
        await #expect(throws: CDCTransportError.maintenanceSessionReleased) {
            try await session.send(maintenanceRequest(.screenStatus, sequence: 3))
        }
    }

    @Test
    func advisoryLeaseTransfersAcrossConnectionsAndReturnsToCurrentConnection() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("slashvibe-maintenance-transfer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/dev/test-slashvibe-screen"
        let firstCalls = MaintenancePOSIXCalls()
        let secondCalls = MaintenancePOSIXCalls()
        let first = POSIXCDCConnection(
            path: path,
            systemCalls: firstCalls.systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )
        let second = POSIXCDCConnection(
            path: path,
            systemCalls: secondCalls.systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )

        try await first.open()
        let lease = try #require(first.detachOwnershipLease())
        await first.close()
        try second.installBorrowedOwnershipLease(lease)
        try await second.open()
        await second.close()

        #expect(throws: POSIXCDCConnectionError.self) {
            _ = try POSIXCDCPortOwnershipLease.acquire(portPath: path, lockDirectory: directory)
        }
        try second.assumeOwnership(of: lease)
        await second.close()
        let replacement = try POSIXCDCPortOwnershipLease.acquire(
            portPath: path,
            lockDirectory: directory
        )
        replacement.release()
    }

    @Test
    func maintenanceRetainsAdvisoryLeaseAcrossDisconnectFailureRetryAndRuntimeRelease() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("slashvibe-maintenance-lifecycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "/dev/test-slashvibe-screen"
        let first = POSIXCDCConnection(
            path: path,
            systemCalls: MaintenanceRealFDCalls().systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )
        let failed = POSIXCDCConnection(
            path: path,
            systemCalls: MaintenanceRealFDCalls(openError: EIO).systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )
        let recovered = POSIXCDCConnection(
            path: path,
            systemCalls: MaintenanceRealFDCalls().systemCalls,
            startsReadLoop: false,
            ownershipLeaseDirectory: directory
        )
        let factory = MaintenanceAnyConnectionFactory([first, failed, recovered])
        let transport = CDCTransport(
            serialPath: path,
            discoverPaths: { [path] },
            makeConnection: { _ in factory.next() }
        )
        await transport.start()
        let session = try await transport.acquireFirmwareUpdateSession()
        let events = MaintenanceEventRecorder(stream: session.events)

        expectMaintenanceLeaseIsHeld(path: path, directory: directory)
        await first.close()
        try await screenLinkEventually { events.disconnectedCount > 0 }
        expectMaintenanceLeaseIsHeld(path: path, directory: directory)

        try await screenLinkEventually { factory.remainingCount == 1 }
        expectMaintenanceLeaseIsHeld(path: path, directory: directory)
        try await screenLinkEventually { factory.remainingCount == 0 && events.connectedCount == 2 }
        expectMaintenanceLeaseIsHeld(path: path, directory: directory)

        await session.release()
        expectMaintenanceLeaseIsHeld(path: path, directory: directory)
        await transport.stop()

        let replacement = try POSIXCDCPortOwnershipLease.acquire(
            portPath: path,
            lockDirectory: directory
        )
        replacement.release()
    }

    /// Maintenance requests are framed on address 5, one frame per request; runtime debug commands and maintenance debug commands are both framed on address 4, with no newline inside the frame.
    @Test
    func maintenanceRequestsAreAddress5FramesAndDebugCommandsAreSingleAddress4Lines() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        try await establishRuntimeBinding(states: states)
        try await transport.requestInputDiagnostics()
        try await transport.sendInputCommand(.rotateNext)
        let session = try await transport.acquireFirmwareUpdateSession()

        let request = try USBMaintenanceRequest(
            operation: .screenData, sequence: 7, argument: 2, payload: Data([0x7E, 0x7D]))
        try await session.send(request)
        try await session.send(debugCommand: "SVDBG:TXUSB STATUS")
        // The device drops debug frames containing a newline, so sending such a command would only wait until timeout.
        await #expect(throws: CDCTransportError.invalidControlPayload) {
            try await session.send(debugCommand: "SVDBG:TXUSB STATUS\r\n")
        }
        await session.release()
        await transport.stop()

        #expect(connection.bodies(at: .maintenance) == [request.encoded()])
        #expect(connection.bodies(at: .debug) == [
            Data("SVDBG:UI INPUT".utf8),
            Data("SVDBG:KEY DOWN".utf8),
            Data("SVDBG:TXUSB STATUS".utf8),
        ])
    }

    /// Address 5 replies go only to this connection's maintenance reservation; replies that do not match the contract structure are not delivered, and after the reservation is released they no longer enter the stream.
    @Test
    func maintenanceResultsReachOnlyTheActiveReservation() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        try await establishRuntimeBinding(states: states)
        let session = try await transport.acquireFirmwareUpdateSession()
        let events = MaintenanceEventRecorder(stream: session.events)
        let acknowledgement = USBMaintenanceResult(
            operation: .screenData, sequence: 7, detail: .acknowledgement(argument: 512, acceptedLength: 2))
        let done = USBMaintenanceResult(operation: .screenEnd, sequence: 8, detail: .screenDone(written: 514, partition: "ota_1"))

        connection.send(.maintenance, Data([0x80, 0x11, 0x07, 0x00]))
        connection.send(.maintenance, Data([0x80, 0x11, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x00]))
        connection.send(.maintenance, CDCHex.data("80110700000200000200"))
        connection.send(.maintenance, CDCHex.data("83120800020200006f74615f31"), chunks: 3)
        try await screenLinkEventually { events.results == [acknowledgement, done] }
        await session.release()
        // Reservation released: late replies on the same connection no longer enter the stream.
        try await screenLinkEventually { states.contains(phase: .ready, generation: 3) }
        connection.send(.maintenance, CDCHex.data("80110700000200000200"))
        // wait-exempt: a quiet period: no late maintenance result arrives for 20 ms after release.
        for _ in 0..<20 where events.results == [acknowledgement, done] {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(events.results == [acknowledgement, done])
        await transport.stop()
    }

    /// Lightweight status queries complete under the runtime write permit: TXUSB goes through one line of text on address 4, mic through one request
    /// on address 5; no maintenance reservation is created, no degraded is published, and the address 1 session is kept.
    @Test
    func lightMaintenanceQueriesRunUnderRuntimePermitWithoutTearingDownTheSession() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        try await establishRuntimeBinding(states: states)

        async let usb = transport.queryControllerUSBStatus()
        try await connection.waitUntil { frames in
            frames.filter { $0.address == .debug }.count == 1
        }
        connection.send(.debug, Data("SVDBG:TXUSB start=1 state=READY usb_now=1 enum=1 protocol=1".utf8))
        #expect(try await usb == ControllerUSBObservation(connected: true, protocolReady: true))

        let request = try USBMaintenanceRequest(operation: .controllerStatus, sequence: 1, argument: 0)
        async let mic = transport.queryMicFirmwareStatus(target: .tx)
        try await connection.waitUntil { frames in
            frames.filter { $0.address == .maintenance }.count == 1
        }
        #expect(connection.bodies(at: .maintenance) == [request.encoded()])
        connection.send(.maintenance, Self.bridgeStatus(operation: .controllerStatus, sequence: 1, revision: 0x01020304))
        connection.send(.maintenance, Self.acknowledgement(operation: .controllerStatus, sequence: 1))
        #expect(try await mic == MicFirmwareObservation(
            state: 0, detail: 0, nextOffset: 0, maximumChunkSize: 192, revision: 0x01020304))

        #expect(states.contains(phase: .ready, generation: 1))
        #expect(!states.contains(phase: .degraded))
        #expect(states.values.last?.phase == .ready)
        await transport.stop()
    }

    /// A reply with a mismatched operation or sequence does not complete the in-flight query; it times out per budget and the session is kept;
    /// while a maintenance session is active, lightweight queries cannot get the runtime write permit and are rejected with a busy-class error.
    @Test
    func lightStatusQueriesRejectMismatchedRepliesAndPauseDuringMaintenance() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport(connection: connection)
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        try await establishRuntimeBinding(states: states)

        async let mic = transport.queryMicFirmwareStatus(target: .rx, timeout: .milliseconds(300))
        try await connection.waitUntil { frames in
            frames.filter { $0.address == .maintenance }.count == 1
        }
        connection.send(.maintenance, Self.bridgeStatus(operation: .receiverStatus, sequence: 2, revision: 0x99))
        connection.send(.maintenance, Self.bridgeStatus(operation: .controllerStatus, sequence: 1, revision: 0x99))
        do {
            _ = try await mic
            Issue.record("expected the mismatched query to time out")
        } catch let error as MicFirmwareTransportError {
            #expect(error == .timeout)
        }
        #expect(states.contains(phase: .ready, generation: 1))

        let session = try await transport.acquireFirmwareUpdateSession()
        await #expect(throws: CDCTransportError.runtimeSuspended) {
            try await transport.queryMicFirmwareStatus(target: .rx)
        }
        await #expect(throws: CDCTransportError.runtimeSuspended) {
            try await transport.queryControllerUSBStatus()
        }
        await session.release()
        await transport.stop()
    }

    /// Address 5 reply body for bridge status and ACK (0x84 / 0x80, layout same as USBMaintenanceCodec.decodeResult).
    private static func bridgeStatus(
        operation: USBMaintenanceOperation, sequence: UInt16, revision: UInt32
    ) -> Data {
        Data([0x84, operation.rawValue])
            + USBBinaryCodec.uint16(sequence)
            + [UInt8(0), UInt8(0)]
            + USBBinaryCodec.uint32(0)
            + USBBinaryCodec.uint16(192)
            + USBBinaryCodec.uint32(revision)
    }

    private static func acknowledgement(
        operation: USBMaintenanceOperation, sequence: UInt16
    ) -> Data {
        Data([0x80, operation.rawValue])
            + USBBinaryCodec.uint16(sequence)
            + USBBinaryCodec.uint32(0)
            + USBBinaryCodec.uint16(0)
    }

    private func makeTransport(connection: any CDCConnection) -> CDCTransport {
        CDCTransport(
            serialPath: "/dev/test-slashvibe-screen",
            discoverPaths: { ["/dev/test-slashvibe-screen"] },
            makeConnection: { _ in connection }
        )
    }

    /// Runtime writes (sendInputCommand etc.) require a session binding: the runtime path is only available after `.ready` (generation 1).
    /// The maintenance channel (acquisition / session.write) does not depend on binding.
    private func establishRuntimeBinding(states: CDCStateRecorder) async throws {
        try await screenLinkEventually { states.contains(phase: .ready, generation: 1) }
    }

    private func maintenanceRequest(
        _ operation: USBMaintenanceOperation, sequence: UInt16 = 1, argument: UInt32 = 0
    ) throws -> USBMaintenanceRequest {
        try USBMaintenanceRequest(operation: operation, sequence: sequence, argument: argument)
    }

    private func makeTransport(factory: CDCConnectionFactory) -> CDCTransport {
        CDCTransport(
            serialPath: "/dev/test-slashvibe-screen",
            discoverPaths: { ["/dev/test-slashvibe-screen"] },
            makeConnection: { _ in factory.next() }
        )
    }
}

private final class MaintenanceAnyConnectionFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [any CDCConnection]

    init(_ connections: [any CDCConnection]) { self.connections = connections }

    var remainingCount: Int { lock.withLock { connections.count } }

    func next() -> any CDCConnection {
        lock.withLock {
            precondition(!connections.isEmpty)
            return connections.removeFirst()
        }
    }
}

private final class MaintenanceDelayedOwnershipConnection: CDCConnectionOwnershipTransfer, @unchecked Sendable {
    let bytes: AsyncStream<Data>
    var ownershipPath: String? { connection.ownershipPath }

    private let connection: POSIXCDCConnection
    private let beforeOpen: @Sendable () async -> Void

    init(
        connection: POSIXCDCConnection,
        beforeOpen: @escaping @Sendable () async -> Void
    ) {
        self.connection = connection
        self.beforeOpen = beforeOpen
        bytes = connection.bytes
    }

    func open() async throws {
        await beforeOpen()
        try await connection.open()
    }

    func close() async { await connection.close() }
    func write(_ data: Data) async throws { try await connection.write(data) }
    func detachOwnershipLease() -> POSIXCDCPortOwnershipLease? {
        connection.detachOwnershipLease()
    }
    func installBorrowedOwnershipLease(_ lease: POSIXCDCPortOwnershipLease) throws {
        try connection.installBorrowedOwnershipLease(lease)
    }
    func assumeOwnership(of lease: POSIXCDCPortOwnershipLease) throws {
        try connection.assumeOwnership(of: lease)
    }
}

private final class MaintenancePathDiscovery: @unchecked Sendable {
    private let lock = NSLock()
    private var storedPaths: [String]

    init(_ paths: [String]) { storedPaths = paths }
    var paths: [String] { lock.withLock { storedPaths } }
    func set(_ paths: [String]) { lock.withLock { storedPaths = paths } }
}

private final class MaintenanceEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [FirmwareMaintenanceSessionEvent] = []

    init(stream: AsyncStream<FirmwareMaintenanceSessionEvent>) {
        Task { [weak self] in
            for await event in stream { self?.lock.withLock { self?.events.append(event) } }
        }
    }

    var lines: [String] {
        lock.withLock {
            events.compactMap { if case .line(let line) = $0 { line } else { nil } }
        }
    }

    var results: [USBMaintenanceResult] {
        lock.withLock {
            events.compactMap { if case .result(let result) = $0 { result } else { nil } }
        }
    }

    var connectedCount: Int {
        lock.withLock {
            events.count { if case .connected = $0 { true } else { false } }
        }
    }

    var disconnectedCount: Int {
        lock.withLock {
            events.count { if case .disconnected = $0 { true } else { false } }
        }
    }
}

/// Runtime write arrival counter: `waitForTarget` polls with a bound and throws if the target is not reached by the deadline.
actor MaintenanceArrivalCounter {
    private let target: Int
    private var count = 0

    init(target: Int) { self.target = target }

    func arrive() {
        count += 1
    }

    func waitForTarget(
        timeout: Duration = .seconds(10),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        guard await eventuallyHolds(timeout: timeout, sourceLocation: sourceLocation, { await self.count >= self.target }) else {
            throw MaintenanceTestError.timedOut("runtime writes did not reach target \(target)")
        }
    }
}

actor MaintenanceOneShotBarrier {
    private(set) var hasEntered = false
    private var consumed = false
    private var continuation: CheckedContinuation<Void, Never>?

    func pause() async {
        guard !consumed else { return }
        consumed = true
        hasEntered = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

enum MaintenanceTestError: Error {
    case openFailed
    case timedOut(String)
}

private final class MaintenancePOSIXCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var nextDescriptor: Int32 = 20

    var systemCalls: POSIXCDCSystemCalls {
        POSIXCDCSystemCalls(
            open: { [self] _ in
                lock.withLock {
                    defer { nextDescriptor += 1 }
                    return (nextDescriptor, nil)
                }
            },
            setExclusive: { _ in nil },
            configureRawMode: { _ in nil },
            setDTRAndRTS: { _ in nil },
            flushInput: { _ in },
            close: { _ in }
        )
    }
}

private final class MaintenanceRealFDCalls: @unchecked Sendable {
    private let lock = NSLock()
    private let openError: Int32?
    private var storedOpenCount = 0
    private var storedCloseCount = 0

    init(openError: Int32? = nil) {
        self.openError = openError
    }

    var openCount: Int { lock.withLock { storedOpenCount } }
    var closeCount: Int { lock.withLock { storedCloseCount } }

    var systemCalls: POSIXCDCSystemCalls {
        POSIXCDCSystemCalls(
            open: { [self] _ in
                lock.withLock { storedOpenCount += 1 }
                if let openError { return (-1, openError) }
                let descriptor = Darwin.open("/dev/null", O_RDWR | O_CLOEXEC)
                return descriptor >= 0 ? (descriptor, nil) : (descriptor, errno)
            },
            setExclusive: { _ in nil },
            configureRawMode: { _ in nil },
            setDTRAndRTS: { _ in nil },
            flushInput: { _ in },
            close: { [self] descriptor in
                lock.withLock { storedCloseCount += 1 }
                Darwin.close(descriptor)
            }
        )
    }
}

private func expectMaintenanceLeaseIsHeld(path: String, directory: URL) {
    #expect(throws: POSIXCDCConnectionError.self) {
        _ = try POSIXCDCPortOwnershipLease.acquire(
            portPath: path,
            lockDirectory: directory
        )
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
