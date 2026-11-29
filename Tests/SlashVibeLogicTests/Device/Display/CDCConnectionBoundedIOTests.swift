import Darwin
import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite(.serialized)
struct CDCConnectionBoundedIOTests {
    @Test
    func sustainedEAGAINReachesDeadlineAndReleasesOwnership() async throws {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection(timeout: .milliseconds(30))
        try await connection.open()
        let started = ContinuousClock.now
        await #expect(throws: POSIXCDCConnectionError.writeTimedOut) {
            try await connection.write(Data([1, 2, 3]))
        }
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(fixture.closeCount == 1)
        let replacement = fixture.connection()
        try await replacement.open()
        await replacement.close()
    }

    @Test
    func cancellationStopsSustainedEAGAINWithoutWaitingForDeadline() async throws {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        let writing = Task { try await connection.write(Data([1])) }
        try await fixture.waitForWrite()
        writing.cancel()
        await #expect(throws: CancellationError.self) { try await writing.value }
        #expect(fixture.closeCount == 0)
        fixture.allowWrite(count: 1)
        try await connection.write(Data([2]))
        await connection.close()
        #expect(fixture.closeCount == 1)
    }

    @Test
    func closePreventsFurtherUseOfDescriptor() async throws {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        let writing = Task { try await connection.write(Data([1])) }
        try await fixture.waitForWrite()
        await connection.close()
        await #expect(throws: POSIXCDCConnectionError.notOpen) { try await writing.value }
        #expect(!fixture.usedClosedDescriptor)
        #expect(fixture.closeCount == 1)
    }

    @Test(.bug(id: "cdc-writer-transition-cancels-before-permit-swap",
               "On a generation change an in-flight write ended randomly with staleWrite instead of CancellationError"))
    func invalidationCancelsActiveWriteAndAllowsReplacement() async throws {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        let writer = CDCWriter()
        let source = ObjectIdentifier(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1, source: source, generation: 1))
        let permit = CDCWritePermit(owner: .runtime, lifecycleEpoch: 1, ownershipEpoch: 1, source: source, generation: 1)
        let writing = Task { try await writer.write(Data([1]), to: connection, permit: permit, priority: .snapshot) }
        try await fixture.waitForWrite()
        let started = ContinuousClock.now
        #expect(await writer.invalidate(lifecycleEpoch: 2, ownershipEpoch: 1, generation: 1))
        #expect(ContinuousClock.now - started < .seconds(1))
        await #expect(throws: CancellationError.self) { try await writing.value }
        #expect(fixture.closeCount == 0)
        await connection.close()
        let replacement = fixture.connection()
        try await replacement.open()
        #expect(await writer.activateRuntime(lifecycleEpoch: 3, ownershipEpoch: 1, source: ObjectIdentifier(replacement), generation: 2))
        await replacement.close()
    }

    @Test
    func maintenanceTransitionDrainsWithoutCancellingSameConnection() async throws {
        let fixture = BoundedIOFixture(writeCounts: [1])
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        let writer = CDCWriter()
        let source = ObjectIdentifier(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1, source: source, generation: 1))
        let permit = CDCWritePermit(owner: .runtime, lifecycleEpoch: 1, ownershipEpoch: 1, source: source, generation: 1)
        let frame = Data([1, 2, 3])
        let writing = Task { try await writer.write(frame, to: connection, permit: permit, priority: .snapshot) }
        try await fixture.waitForWrite(minimumAttempts: 2)
        let transition = Task {
            let activated = await writer.activateMaintenance(reservationID: UUID(), lifecycleEpoch: 1, ownershipEpoch: 2, source: source, generation: 1)
            #expect(fixture.writtenBytes == frame)
            fixture.markHandoffCompleted()
            return activated
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.writtenBytes == Data([1]))
        #expect(!fixture.handoffCompleted)
        #expect(fixture.closeCount == 0)
        fixture.allowWrite(count: 2)
        try await writing.value
        #expect(await transition.value)
        #expect(fixture.handoffCompleted)
        #expect(fixture.writtenBytes == frame)
        #expect(fixture.closeCount == 0)
        #expect(!fixture.usedClosedDescriptor)
        await connection.close()
    }

    @Test(.bug(id: "cdc-writer-transition-cancels-before-permit-swap",
               "On a generation change an in-flight write ended randomly with staleWrite instead of CancellationError"),
          arguments: [false, true])
    func physicalIdentityChangeCancelsActiveWrite(changesSource: Bool) async throws {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        let writer = CDCWriter()
        let source = ObjectIdentifier(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1, source: source, generation: 1))
        let permit = CDCWritePermit(owner: .runtime, lifecycleEpoch: 1, ownershipEpoch: 1, source: source, generation: 1)
        let writing = Task { try await writer.write(Data([1]), to: connection, permit: permit, priority: .snapshot) }
        try await fixture.waitForWrite()
        let replacement = fixture.connection()
        let started = ContinuousClock.now
        #expect(await writer.activateRuntime(
            lifecycleEpoch: 2,
            ownershipEpoch: 1,
            source: changesSource ? ObjectIdentifier(replacement) : source,
            generation: changesSource ? 1 : 2
        ))
        #expect(ContinuousClock.now - started < .seconds(1))
        await #expect(throws: CancellationError.self) { try await writing.value }
        #expect(fixture.closeCount == 0)
        await connection.close()
        #expect(fixture.closeCount == 1)
    }

    @Test
    func cancellationAfterPartialFrameClosesConnection() async throws {
        let fixture = BoundedIOFixture(writeCounts: [1])
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        let writing = Task { try await connection.write(Data([1, 2])) }
        try await fixture.waitForWrite(minimumAttempts: 2)
        writing.cancel()
        await #expect(throws: CancellationError.self) { try await writing.value }
        #expect(fixture.closeCount == 1)
        #expect(fixture.writtenBytes == Data([1]))
    }

    @Test
    func cancellingIdleByteConsumerClosesConnection() async throws {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection(reads: true)
        try await connection.open()
        let consumer = Task { for await _ in connection.bytes {} }
        try await Task.sleep(for: .milliseconds(10))
        consumer.cancel()
        await consumer.value
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while fixture.closeCount == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(fixture.closeCount == 1)
        await connection.close()
    }

    @Test
    func eofDrainsBufferedPrefixThenTerminates() async throws {
        let fixture = BoundedIOFixture(readChunks: 2, endsAfterReadChunks: true)
        defer { fixture.cleanup() }
        let connection = fixture.connection(reads: true, capacity: 2)
        try await connection.open()
        var received: [Data] = []
        for await chunk in connection.bytes { received.append(chunk) }
        #expect(received == [Data([1]), Data([2])])
        #expect(fixture.closeCount == 1)
        await connection.close()
    }

    @Test
    func emptyWriteStillRequiresOpenConnection() async {
        let fixture = BoundedIOFixture()
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        await #expect(throws: POSIXCDCConnectionError.notOpen) {
            try await connection.write(Data())
        }
    }

    @Test
    func overflowEndsConnectionWithoutJoiningBytesAcrossAGap() async throws {
        let fixture = BoundedIOFixture(readChunks: 3)
        defer { fixture.cleanup() }
        let connection = fixture.connection(reads: true, capacity: 2)
        try await connection.open()
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while fixture.closeCount == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(fixture.closeCount == 1)
        await connection.close()
        var received: [Data] = []
        for await chunk in connection.bytes { received.append(chunk) }
        #expect(received == [Data([1]), Data([2])])
        await #expect(throws: POSIXCDCConnectionError.receiveBufferOverflow) {
            try await connection.write(Data([9]))
        }
    }

    @Test
    func partialWritesPreserveEveryByteAndZeroWriteFails() async throws {
        let fixture = BoundedIOFixture(writeCounts: [1, -1, 2, 0])
        defer { fixture.cleanup() }
        let connection = fixture.connection()
        try await connection.open()
        try await connection.write(Data([1, 2, 3]))
        #expect(fixture.writtenBytes == Data([1, 2, 3]))
        await #expect(throws: POSIXCDCConnectionError.writeFailed(EIO)) {
            try await connection.write(Data([4]))
        }
        #expect(fixture.closeCount == 1)
    }

}

private final class BoundedIOFixture: @unchecked Sendable {
    private let lock = NSLock()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cdc-bounded-\(UUID())")
    private var writes = 0
    private var closes = 0
    private var closed = false
    private var usedAfterClose = false
    private var remainingReadChunks: Int
    private let endsAfterReadChunks: Bool
    private var nextReadByte: UInt8 = 1
    private var writeCounts: [Int]
    private var accepted = Data()
    private var completedHandoff = false

    init(readChunks: Int = 0, writeCounts: [Int] = [], endsAfterReadChunks: Bool = false) {
        remainingReadChunks = readChunks
        self.endsAfterReadChunks = endsAfterReadChunks
        self.writeCounts = writeCounts
    }

    var closeCount: Int { lock.withLock { closes } }
    var usedClosedDescriptor: Bool { lock.withLock { usedAfterClose } }
    var writtenBytes: Data { lock.withLock { accepted } }
    var handoffCompleted: Bool { lock.withLock { completedHandoff } }

    func connection(timeout: Duration = .seconds(5), reads: Bool = false, capacity: Int = 64) -> POSIXCDCConnection {
        let calls = POSIXCDCSystemCalls(
            open: { [self] _ in lock.withLock { closed = false }; return (10, nil) },
            setExclusive: { _ in nil },
            configureRawMode: { _ in nil },
            setDTRAndRTS: { _ in nil },
            flushInput: { _ in },
            close: { [self] _ in lock.withLock { closes += 1; closed = true } },
            write: { [self] _, buffer in
                lock.withLock {
                    writes += 1
                    usedAfterClose = usedAfterClose || closed
                    let count = writeCounts.isEmpty ? -1 : writeCounts.removeFirst()
                    if count > 0 { accepted.append(contentsOf: buffer.prefix(count)) }
                    return (count, count < 0 ? EAGAIN : 0)
                }
            },
            read: { [self] _, buffer in
                lock.withLock {
                    usedAfterClose = usedAfterClose || closed
                    guard remainingReadChunks > 0 else {
                        return endsAfterReadChunks ? (0, 0) : (-1, EAGAIN)
                    }
                    remainingReadChunks -= 1
                    buffer[0] = nextReadByte
                    nextReadByte += 1
                    return (1, 0)
                }
            }
        )
        return POSIXCDCConnection(
            path: "/dev/test-cdc-bounded",
            systemCalls: calls,
            startsReadLoop: reads,
            ownershipLeaseDirectory: directory,
            writeTimeout: timeout,
            byteBufferCapacity: capacity
        )
    }

    func waitForWrite(minimumAttempts: Int = 1) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while lock.withLock({ writes < minimumAttempts }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(lock.withLock { writes >= minimumAttempts })
    }

    func allowWrite(count: Int) { lock.withLock { writeCounts = [count] } }

    func markHandoffCompleted() { lock.withLock { completedHandoff = true } }

    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}
