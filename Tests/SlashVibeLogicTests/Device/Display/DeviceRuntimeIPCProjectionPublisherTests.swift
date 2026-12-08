import Foundation
import Testing
import SlashVibeDeviceProtocols
@testable import SlashVibeDeviceClient

/// The publisher's handling of in-flight, pending, resend and rejection.
/// Contract: the Mac side of "Session state synchronization" in the firmware repo's USB communication refactor document.
@Suite
struct DeviceRuntimeIPCProjectionPublisherTests {
    private static let generation = EndpointBindingGeneration(rawValue: 3)
    private static let digestMismatch = USBSnapshotRejectReason.digestMismatch

    @Test
    func commitAdvancesTheBaselineAndIdenticalContentIsNotSentAgain() async throws {
        let harness = Harness()
        defer { harness.stop() }

        let submitted = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(submitted == .submitted)
        let full = try await harness.transactionWritten(at: 0)
        #expect(full.mode == .full && full.snapshotNumber == 1 && full.targetVersion == 1)

        harness.transport.deliver(.committed(version: full.targetVersion, digest: full.digest, duplicate: false), for: full)
        let first = await harness.commits.wait(until: 1)
        #expect(first == [.applied(sequence: 1, snapshot: Self.snapshot(1, elapsed: 1))])

        let next = await harness.publish(Self.snapshot(2, elapsed: 2))
        #expect(next == .submitted)
        let delta = try await harness.transactionWritten(at: 1)
        #expect(delta.mode == .delta && delta.snapshotNumber == 2 && delta.targetVersion == 2)
        harness.transport.deliver(.committed(version: delta.targetVersion, digest: delta.digest, duplicate: false), for: delta)
        let second = await harness.commits.wait(until: 2)
        #expect(second.last == .applied(sequence: 2, snapshot: Self.snapshot(2, elapsed: 2)))

        let identical = await harness.publish(Self.snapshot(3, elapsed: 2))
        #expect(identical == .unchanged)
        #expect(harness.transport.writeCount == 2)
    }

    @Test
    func resultsThatDoNotMatchTheInFlightSnapshotAreIgnored() async throws {
        let harness = Harness()
        defer { harness.stop() }

        let submitted = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(submitted == .submitted)
        let inFlight = try await harness.transactionWritten(at: 0)
        harness.transport.deliver(.committed(version: inFlight.targetVersion, digest: inFlight.digest ^ 1, duplicate: false), for: inFlight)
        harness.transport.deliver(
            .committed(version: inFlight.targetVersion, digest: inFlight.digest, duplicate: false),
            for: TransactionHeader(snapshotNumber: inFlight.snapshotNumber + 9, targetVersion: inFlight.targetVersion, digest: inFlight.digest))
        harness.transport.deliver(
            .committed(version: inFlight.targetVersion, digest: inFlight.digest, duplicate: false),
            for: inFlight, generation: EndpointBindingGeneration(rawValue: 2))
        try await Task.sleep(for: .milliseconds(100))
        let ignored = await harness.commits.all
        #expect(ignored.isEmpty)

        // That one is still in flight: publishing again triggers a resend, not a new transaction.
        let resent = await harness.publish(Self.snapshot(2, elapsed: 2))
        #expect(resent == .submitted)
        #expect(harness.transport.writeCount == 2)
        #expect(harness.transport.framesWritten(at: 1) == harness.transport.framesWritten(at: 0))
        harness.transport.deliver(.committed(version: inFlight.targetVersion, digest: inFlight.digest, duplicate: false), for: inFlight)
        let commits = await harness.commits.wait(until: 1)
        #expect(commits.count == 1)
    }

    @Test
    func baselineMismatchRebuildsTheBaselineWithAFullSnapshot() async throws {
        let harness = Harness()
        defer { harness.stop() }

        let submitted = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(submitted == .submitted)
        try await harness.commit(at: 0)
        let applied = await harness.commits.wait(until: 1)
        #expect(applied.count == 1)
        let next = await harness.publish(Self.snapshot(2, elapsed: 2))
        #expect(next == .submitted)
        let delta = try await harness.transactionWritten(at: 1)

        harness.transport.deliver(.rejected(reason: USBSnapshotRejectReason.baselineMismatch), for: delta)
        let refused = await harness.commits.wait(until: 2)
        #expect(refused.last == .rejected(sequence: 2, reason: USBSnapshotRejectReason.baselineMismatch))
        let rebuilt = try await harness.transactionWritten(at: 2)
        #expect(rebuilt.mode == .full && rebuilt.snapshotNumber == 3 && rebuilt.baseVersion == 0)
    }

    @Test
    func invalidPayloadIsRetriedOncePerContent() async throws {
        let harness = Harness()
        defer { harness.stop() }
        let invalidPayload = USBSnapshotRejectReason.invalidPayload

        let submitted = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(submitted == .submitted)
        harness.transport.deliver(.rejected(reason: invalidPayload), for: try await harness.transactionWritten(at: 0))
        let first = await harness.commits.wait(until: 1)
        #expect(first.first == .rejected(sequence: 1, reason: invalidPayload))
        // Start another one and try again.
        let retry = try await harness.transactionWritten(at: 1)
        #expect(retry.snapshotNumber == 2)
        harness.transport.deliver(.rejected(reason: invalidPayload), for: retry)
        let second = await harness.commits.wait(until: 2)
        #expect(second.count == 2)
        // The same content is not attempted again.
        let refused = await harness.publish(Self.snapshot(2, elapsed: 1))
        #expect(refused == .unchanged)
        #expect(harness.transport.writeCount == 2)

        // With changed content, that retry becomes available again.
        let changed = await harness.publish(Self.snapshot(3, elapsed: 2))
        #expect(changed == .submitted)
        harness.transport.deliver(.rejected(reason: invalidPayload), for: try await harness.transactionWritten(at: 2))
        let freshRetry = try await harness.transactionWritten(at: 3)
        #expect(freshRetry.snapshotNumber == 4)
        harness.transport.deliver(.rejected(reason: invalidPayload), for: freshRetry)
        let fourth = await harness.commits.wait(until: 4)
        #expect(fourth.count == 4)
        #expect(harness.transport.writeCount == 4)
        let stillRefused = await harness.publish(Self.snapshot(4, elapsed: 2))
        #expect(stillRefused == .unchanged)
    }

    @Test
    func capacityAndDigestMismatchesAreReportedWithoutRetry() async throws {
        let harness = Harness()
        defer { harness.stop() }

        let submitted = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(submitted == .submitted)
        harness.transport.deliver(.rejected(reason: Self.digestMismatch), for: try await harness.transactionWritten(at: 0))
        let first = await harness.commits.wait(until: 1)
        #expect(first == [.rejected(sequence: 1, reason: Self.digestMismatch)])
        #expect(harness.transport.writeCount == 1)
        let unchanged = await harness.publish(Self.snapshot(2, elapsed: 1))
        #expect(unchanged == .unchanged)
        #expect(harness.transport.writeCount == 1)

        // Retry only when the content changed; insufficient capacity is likewise not retried.
        let changed = await harness.publish(Self.snapshot(3, elapsed: 2))
        #expect(changed == .submitted)
        let capacity = try await harness.transactionWritten(at: 1)
        harness.transport.deliver(.rejected(reason: USBSnapshotRejectReason.capacityExceeded), for: capacity)
        let second = await harness.commits.wait(until: 2)
        #expect(second.last == .rejected(sequence: 3, reason: USBSnapshotRejectReason.capacityExceeded))
        #expect(harness.transport.writeCount == 2)
        let sameAgain = await harness.publish(Self.snapshot(4, elapsed: 2))
        #expect(sameAgain == .unchanged)
    }

    @Test
    func aRefusedSnapshotOnlyGivesUpItsOwnContent() async throws {
        let harness = Harness()
        defer { harness.stop() }

        let first = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(first == .submitted)
        let second = await harness.publish(Self.snapshot(2, elapsed: 2))
        #expect(second == .submitted)
        let refused = try await harness.transactionWritten(at: 0)
        harness.transport.deliver(.rejected(reason: Self.digestMismatch), for: refused)

        // The content queued behind has not been sent yet and goes out as usual; the rejected one was not committed, so it is a full snapshot.
        let queued = try await harness.transactionWritten(at: 2)
        #expect(queued.snapshotNumber == 2 && queued.mode == .full)
        harness.transport.deliver(.committed(version: queued.targetVersion, digest: queued.digest, duplicate: false), for: queued)
        let commits = await harness.commits.wait(until: 2)
        #expect(commits == [
            .rejected(sequence: 1, reason: Self.digestMismatch),
            .applied(sequence: 2, snapshot: Self.snapshot(2, elapsed: 2)),
        ])
    }

    @Test
    func aNewBindingGenerationStartsOverWithAFullSnapshot() async throws {
        let harness = Harness()
        defer { harness.stop() }

        let submitted = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(submitted == .submitted)
        try await harness.commit(at: 0)
        let applied = await harness.commits.wait(until: 1)
        #expect(applied.count == 1)

        let rebound = EndpointBindingGeneration(rawValue: 4)
        let next = await harness.publish(Self.snapshot(2, elapsed: 2), generation: rebound)
        #expect(next == .submitted)
        let full = try await harness.transactionWritten(at: 1)
        #expect(full.mode == .full && full.snapshotNumber == 1 && full.targetVersion == 1)
    }

    @Test
    func writeFailuresAreReportedAndLeaveTheContentRetryable() async throws {
        let harness = Harness()
        defer { harness.stop() }

        harness.transport.failNextWrite(with: .unavailable)
        let unavailable = await harness.publish(Self.snapshot(1, elapsed: 1))
        #expect(unavailable == .unavailable)
        harness.transport.failNextWrite(with: .superseded)
        let superseded = await harness.publish(Self.snapshot(2, elapsed: 1))
        #expect(superseded == .superseded)

        let submitted = await harness.publish(Self.snapshot(3, elapsed: 1))
        #expect(submitted == .submitted)
        let late = try await harness.transactionWritten(at: 2)
        harness.transport.deliver(.committed(version: late.targetVersion, digest: late.digest, duplicate: false), for: late)
        let commits = await harness.commits.wait(until: 1)
        #expect(commits.count == 1)
    }

    // MARK: - Helpers

    private static func snapshot(_ sequence: UInt64, elapsed: Int) -> DisplaySnapshot {
        DisplaySnapshot(
            sequence: sequence, mode: .multiTaskBoard,
            taskBoard: TaskBoardSnapshot(
                cards: [TaskCardSnapshot(
                    id: "session-a", providerCode: .claudeCode, title: "\u{4EFB}\u{52A1}", boardState: .run, progressText: "",
                    elapsedSeconds: elapsed)],
                selectedCardID: "session-a",
                generatedAt: Date(timeIntervalSince1970: 0)),
            generatedAt: Date(timeIntervalSince1970: 0))
    }

    /// Header fields of an already written transaction, read after the first fragment's fragment header.
    struct TransactionHeader {
        let snapshotNumber: UInt64
        let mode: USBSnapshotTransactionMode
        let baseVersion: UInt32
        let targetVersion: UInt32
        let digest: UInt32

        init(_ frames: [ScreenPacketFrame]) throws {
            let payload = try #require(frames.first?.payload)
            let transaction = payload.dropFirst(USBSnapshotFragmenter.headerLength)
            mode = try #require(USBSnapshotTransactionMode(rawValue: transaction[transaction.startIndex + 1]))
            snapshotNumber = Self.read(transaction, 2, 8)
            baseVersion = UInt32(Self.read(transaction, 10, 4))
            targetVersion = UInt32(Self.read(transaction, 14, 4))
            digest = UInt32(Self.read(transaction, 18, 4))
        }

        init(snapshotNumber: UInt64, targetVersion: UInt32, digest: UInt32) {
            self.snapshotNumber = snapshotNumber
            self.targetVersion = targetVersion
            self.digest = digest
            mode = .delta
            baseVersion = 0
        }

        private static func read(_ data: Data, _ offset: Int, _ count: Int) -> UInt64 {
            (0..<count).reduce(UInt64(0)) {
                $0 | UInt64(data[data.startIndex + offset + $1]) << (8 * UInt64($1))
            }
        }
    }

    private final class ProjectionTransportDouble: DisplayProjectionTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let results: AsyncStream<DisplaySnapshotResult>.Continuation
        private var writes: [[ScreenPacketFrame]] = []
        private var nextReceipt: DisplayProjectionReceipt?

        let snapshotResults: AsyncStream<DisplaySnapshotResult>

        init() {
            (snapshotResults, results) = AsyncStream.makeStream(of: DisplaySnapshotResult.self)
        }

        var hasCurrentProjectionBinding: Bool { true }

        func currentProjectionContext(
            expectedGeneration: EndpointBindingGeneration
        ) -> CDCProjectionContext? {
            CDCProjectionContext(
                binding: CDCSessionBinding(
                    source: ObjectIdentifier(self), sessionID: 7, generation: expectedGeneration.rawValue),
                deviceInfo: ScreenDeviceInfo(firmwareVersion: "0.3.186", taskCapacity: 32))
        }

        func publishProjection(
            _ frames: [ScreenPacketFrame],
            context: CDCProjectionContext
        ) async -> DisplayProjectionReceipt {
            lock.withLock {
                writes.append(frames)
                let receipt = nextReceipt ?? .submitted
                nextReceipt = nil
                return receipt
            }
        }

        var writeCount: Int { lock.withLock { writes.count } }

        func framesWritten(at index: Int) -> [ScreenPacketFrame] { lock.withLock { writes[index] } }

        /// Waits until the write count is not less than `count`; on timeout records a failure and throws.
        func wait(
            writeCount count: Int,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            try #require(
                await eventuallyHolds(sourceLocation: sourceLocation) { self.writeCount >= count },
                sourceLocation: sourceLocation
            )
        }

        func failNextWrite(with receipt: DisplayProjectionReceipt) {
            lock.withLock { nextReceipt = receipt }
        }

        func deliver(
            _ outcome: USBSnapshotResult.Outcome,
            for transaction: TransactionHeader,
            generation: EndpointBindingGeneration = DeviceRuntimeIPCProjectionPublisherTests.generation
        ) {
            results.yield(DisplaySnapshotResult(
                result: USBSnapshotResult(snapshotNumber: transaction.snapshotNumber, outcome: outcome),
                bindingGeneration: generation))
        }
    }

    private final class CommitLog: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [DisplayProjectionCommit] = []

        func append(_ commit: DisplayProjectionCommit) {
            lock.withLock { items.append(commit) }
        }

        var all: [DisplayProjectionCommit] { lock.withLock { items } }

        /// Waits for at least `count` commit notifications.
        func wait(
            until count: Int,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async -> [DisplayProjectionCommit] {
            await eventuallyHolds(sourceLocation: sourceLocation) { self.all.count >= count }
            return all
        }
    }

    private final class Harness: @unchecked Sendable {
        let transport = ProjectionTransportDouble()
        let commits = CommitLog()
        let publisher: DeviceRuntimeIPCProjectionPublisher
        private let collector: Task<Void, Never>

        init() {
            let publisher = DeviceRuntimeIPCProjectionPublisher(transport: transport)
            let commits = commits
            self.publisher = publisher
            collector = Task {
                for await commit in publisher.commits {
                    commits.append(commit)
                }
            }
        }

        func stop() { collector.cancel() }

        func publish(
            _ snapshot: DisplaySnapshot,
            generation: EndpointBindingGeneration = DeviceRuntimeIPCProjectionPublisherTests.generation
        ) async -> DisplayProjectionReceipt {
            await publisher.publish(DisplayProjectionEnvelope(
                target: LogicalEndpointID(rawValue: "primary-screen"),
                bindingGeneration: generation,
                snapshot: snapshot))
        }

        /// The transaction written the `index`-th time; read it after it has been written.
        func transactionWritten(
            at index: Int,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async throws -> TransactionHeader {
            try await transport.wait(writeCount: index + 1, sourceLocation: sourceLocation)
            return try TransactionHeader(transport.framesWritten(at: index))
        }

        /// Make the transaction written the `index`-th time be handled as a commit.
        func commit(
            at index: Int,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            let transaction = try await transactionWritten(at: index, sourceLocation: sourceLocation)
            transport.deliver(
                .committed(version: transaction.targetVersion, digest: transaction.digest, duplicate: false),
                for: transaction)
        }
    }
}
