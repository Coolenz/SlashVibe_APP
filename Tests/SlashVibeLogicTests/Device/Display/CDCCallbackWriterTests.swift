import SlashVibeDeviceProtocols
import Foundation
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite(.serialized)
struct CDCCallbackWriterTests {
    @Test
    func acknowledgedSnapshotStopsRetryAfterCurrentPhysicalFrame() async throws {
        let connection = CallbackWriterConnection()
        let writer = CDCWriter()
        let permit = Self.permit(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1,
                                            source: permit.source, generation: 1))
        let cancellation = CDCWriteCancellation(stopsAtFrameBoundary: true)
        let batch = Task {
            try await writer.writeBatch([Data([1]), Data([2])], to: connection, permit: permit,
                                        cancellation: cancellation)
        }
        try await connection.waitForFrames(1)
        cancellation.cancel()
        connection.completeFirst()
        await #expect(throws: CancellationError.self) { try await batch.value }
        let control = WriterCompletion()
        writer.enqueueControl(Data([9]), to: connection, permit: permit) { control.record($0) }
        try await connection.waitForFrames(2)
        connection.completeFirst()
        try await control.waitForCount(1)
        #expect(connection.frames == [Data([1]), Data([9])])
        #expect(control.successes == 1)
    }

    @Test
    func physicalCompletionAdvancesBatchAndControlPreemptsAtFrameBoundary() async throws {
        let connection = CallbackWriterConnection()
        let writer = CDCWriter()
        let permit = Self.permit(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1,
                                            source: permit.source, generation: 1))
        let progress = WriterProgress()
        let batch = Task {
            try await writer.writeBatch([Data([1]), Data([2]), Data([3])], to: connection, permit: permit,
                                        onFrameWritten: { index, time in progress.append(index, time) })
        }
        try await connection.waitForFrames(1)
        let control = WriterCompletion()
        writer.enqueueControl(Data([9]), to: connection, permit: permit) { control.record($0) }
        connection.completeFirst()
        try await connection.waitForFrames(2)
        #expect(connection.frames == [Data([1]), Data([9])])
        connection.completeFirst()
        try await connection.waitForFrames(3)
        #expect(control.successes == 1)
        connection.completeFirst()
        try await connection.waitForFrames(4)
        connection.completeFirst()
        try await batch.value
        #expect(connection.frames == [Data([1]), Data([9]), Data([2]), Data([3])])
        #expect(connection.asyncWrites == 0)
        #expect(progress.indices == [0, 1, 2])
        #expect(progress.times.allSatisfy { $0 > 0 })
    }

    @Test
    func externalCancellationStopsBatchWithoutAnotherFrame() async throws {
        let connection = CallbackWriterConnection()
        let writer = CDCWriter()
        let permit = Self.permit(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1,
                                            source: permit.source, generation: 1))
        let cancellation = CDCWriteCancellation()
        let batch = Task {
            try await writer.writeBatch([Data([1]), Data([2])], to: connection, permit: permit,
                                        cancellation: cancellation,
                                        onFrameWritten: { _, _ in cancellation.cancel() })
        }
        try await connection.waitForFrames(1)
        connection.completeFirst()
        await #expect(throws: CancellationError.self) { try await batch.value }
        #expect(connection.frames == [Data([1])])
    }

    @Test
    func pendingWritesAreBoundedAndCancellationReleasesEveryWaiter() async throws {
        let connection = CallbackWriterConnection()
        let writer = CDCWriter()
        let permit = Self.permit(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1,
                                            source: permit.source, generation: 1))
        let completions = WriterCompletion()
        let cancellations = (0..<65).map { _ in
            writer.enqueueControl(Data([1]), to: connection, permit: permit) { completions.record($0) }
        }
        try await completions.waitForCount(1)
        #expect(completions.capacityFailures == 1)
        for cancellation in cancellations { cancellation.cancel() }
        try await completions.waitForCount(65)
        #expect(completions.count == 65)
        #expect(connection.asyncWrites == 0)
    }

    @Test
    func invalidBatchDoesNotReachPhysicalWriter() async throws {
        let connection = CallbackWriterConnection()
        let writer = CDCWriter()
        let permit = Self.permit(connection)
        #expect(await writer.activateRuntime(lifecycleEpoch: 1, ownershipEpoch: 1,
                                            source: permit.source, generation: 1))
        await #expect(throws: CDCWriterError.invalidBatch) {
            try await writer.writeBatch(Array(repeating: Data([1]), count: 4097), to: connection, permit: permit)
        }
        #expect(connection.frames.isEmpty)
    }

    private static func permit(_ connection: CallbackWriterConnection) -> CDCWritePermit {
        CDCWritePermit(owner: .runtime, lifecycleEpoch: 1, ownershipEpoch: 1,
                              source: ObjectIdentifier(connection), generation: 1)
    }
}

private final class CallbackWriterConnection: CDCCallbackWriter, @unchecked Sendable {
    let bytes = AsyncStream<Data> { $0.finish() }
    private let lock = NSLock()
    struct Pending {
        let id: UUID
        let completion: @Sendable (Result<Void, Error>) -> Void
    }
    private var pending: [Pending] = []
    private var recorded: [Data] = []
    private var asyncWriteCount = 0

    var frames: [Data] { lock.withLock { recorded } }
    var asyncWrites: Int { lock.withLock { asyncWriteCount } }
    func open() async throws {}
    func close() async {}
    func write(_ data: Data) async throws {
        lock.withLock { asyncWriteCount += 1 }
        throw CallbackWriterError.asyncPathUsed
    }

    func enqueueWrite(_ data: Data, validation: @escaping @Sendable () -> Bool,
                      completion: @escaping @Sendable (Result<Void, Error>) -> Void) -> CDCWriteCancellation {
        let cancellation = CDCWriteCancellation()
        guard validation() else { completion(.failure(CallbackWriterError.invalidPermit)); return cancellation }
        let id = UUID()
        lock.withLock { recorded.append(data); pending.append(Pending(id: id, completion: completion)) }
        cancellation.install { [weak self] in
            guard let self else { return }
            let removed = self.lock.withLock { () -> Pending? in
                guard let index = self.pending.firstIndex(where: { $0.id == id }) else { return nil }
                return self.pending.remove(at: index)
            }
            removed?.completion(.failure(CancellationError()))
        }
        return cancellation
    }

    func completeFirst() {
        let first = lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }
        first?.completion(.success(()))
    }

    func waitForFrames(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while frames.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(frames.count >= count)
    }
}

private enum CallbackWriterError: Error { case asyncPathUsed, invalidPermit }

private final class WriterCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Result<Void, Error>] = []
    var count: Int { lock.withLock { values.count } }
    var successes: Int { lock.withLock { values.filter { if case .success = $0 { return true }; return false }.count } }
    var capacityFailures: Int {
        lock.withLock { values.filter { if case .failure(CDCWriterError.waiterCapacityExceeded) = $0 { return true }; return false }.count }
    }
    func record(_ value: Result<Void, Error>) { lock.withLock { values.append(value) } }
    func waitForCount(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while self.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(self.count >= count)
    }
}

private final class WriterProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(Int, UInt64)] = []
    var indices: [Int] { lock.withLock { values.map(\.0) } }
    var times: [UInt64] { lock.withLock { values.map(\.1) } }
    func append(_ index: Int, _ time: UInt64) { lock.withLock { values.append((index, time)) } }
}
