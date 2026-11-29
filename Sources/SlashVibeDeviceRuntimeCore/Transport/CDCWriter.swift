import Foundation
import SlashVibeDeviceProtocols
import OSLog

/// All queue advancement is driven by the physical-write-completion callback; the resuming calling coroutine must not take the serial write permission.
final class CDCWriter: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "screenTransport")
    private let queue = DispatchQueue(label: "com.slashvibe.screen.writer", qos: .userInitiated)
    private let permitLock = NSLock()
    private let maximumPendingWrites = 64
    private let maximumBatchFrames = 4096
    private var activePermit = CDCWritePermit(
        owner: .disconnected, lifecycleEpoch: 0, ownershipEpoch: 0,
        source: ObjectIdentifier(CDCDisconnectedConnection.shared), generation: 0
    )
    private var controls: [Write] = []
    private var snapshots: [Write] = []
    private var active: Write?
    private var count = 0
    private var transitions: [@Sendable () -> Void] = []
    private var wakeGeneration: UInt64 = 0

    func activateRuntime(lifecycleEpoch: UInt64, ownershipEpoch: UInt64,
                         source: ObjectIdentifier, generation: UInt64) async -> Bool {
        await transition(to: CDCWritePermit(owner: .runtime, lifecycleEpoch: lifecycleEpoch,
                         ownershipEpoch: ownershipEpoch, source: source, generation: generation))
    }

    func activateMaintenance(reservationID: UUID, lifecycleEpoch: UInt64, ownershipEpoch: UInt64,
                             source: ObjectIdentifier, generation: UInt64) async -> Bool {
        await transition(to: CDCWritePermit(owner: .maintenance(reservationID), lifecycleEpoch: lifecycleEpoch,
                         ownershipEpoch: ownershipEpoch, source: source, generation: generation))
    }

    func invalidate(lifecycleEpoch: UInt64, ownershipEpoch: UInt64, generation: UInt64) async -> Bool {
        let source = permitLock.withLock { activePermit.source }
        return await transition(to: CDCWritePermit(owner: .disconnected, lifecycleEpoch: lifecycleEpoch,
                                ownershipEpoch: ownershipEpoch, source: source, generation: generation))
    }

    func isCurrent(_ permit: CDCWritePermit) -> Bool {
        permitLock.withLock { permit == activePermit && activePermit.owner != .disconnected }
    }

    func write(_ data: Data, to connection: any CDCConnection,
               permit: CDCWritePermit, priority: CDCWritePriority) async throws {
        try await writeBatch([data], to: connection, permit: permit, priority: priority)
    }

    func writeBatch(
        _ frames: [Data], to connection: any CDCConnection,
        permit: CDCWritePermit, priority: CDCWritePriority = .snapshot,
        cancellation: CDCWriteCancellation? = nil,
        interFrameDelay: @escaping @Sendable () -> Duration = { .zero },
        beforeFrame: @escaping @Sendable (Int) throws -> Void = { _ in },
        onFrameWritten: @escaping @Sendable (Int, UInt64) -> Void = { _, _ in }
    ) async throws {
        let writeCancellation = cancellation ?? CDCWriteCancellation()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                enqueue(frames, to: connection, permit: permit, priority: priority,
                        cancellation: writeCancellation, interFrameDelay: interFrameDelay,
                        beforeFrame: beforeFrame, onFrameWritten: onFrameWritten) {
                    continuation.resume(with: $0)
                }
            }
        } onCancel: { writeCancellation.cancel() }
    }

    @discardableResult
    func enqueueControl(
        _ data: Data, to connection: any CDCConnection, permit: CDCWritePermit,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) -> CDCWriteCancellation {
        let cancellation = CDCWriteCancellation()
        enqueue([data], to: connection, permit: permit, priority: .control, cancellation: cancellation,
                interFrameDelay: { .zero }, beforeFrame: { _ in }, onFrameWritten: { _, _ in }, completion: completion)
        return cancellation
    }

    private func enqueue(
        _ frames: [Data], to connection: any CDCConnection, permit: CDCWritePermit,
        priority: CDCWritePriority, cancellation: CDCWriteCancellation,
        interFrameDelay: @escaping @Sendable () -> Duration,
        beforeFrame: @escaping @Sendable (Int) throws -> Void,
        onFrameWritten: @escaping @Sendable (Int, UInt64) -> Void,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) {
        let write = Write(frames: frames, connection: connection, permit: permit, priority: priority,
                          cancellation: cancellation, delay: interFrameDelay, beforeFrame: beforeFrame,
                          onFrameWritten: onFrameWritten, completion: completion)
        let id = write.id
        cancellation.install { [weak self] in
            self?.queue.async { [weak self] in self?.cancel(id) }
        }
        queue.async { [self] in
            guard !frames.isEmpty, frames.count <= maximumBatchFrames else {
                completion(.failure(CDCWriterError.invalidBatch)); return
            }
            guard count < maximumPendingWrites else {
                completion(.failure(CDCWriterError.waiterCapacityExceeded)); return
            }
            guard !cancellation.isCancelled else { completion(.failure(CancellationError())); return }
            count += 1
            append(write)
            advance()
        }
    }

    private func append(_ write: Write) {
        switch write.priority {
        case .control: controls.append(write)
        case .snapshot: snapshots.append(write)
        }
    }

    private func matches(_ write: Write) -> Bool {
        permitLock.withLock {
            write.permit == activePermit && activePermit.owner != .disconnected &&
                activePermit.source == ObjectIdentifier(write.connection)
        }
    }

    private func advance() {
        guard active == nil else { return }
        let waiting = transitions
        transitions.removeAll()
        for completion in waiting { completion() }
        let now = DispatchTime.now().uptimeNanoseconds
        let write: Write
        if !controls.isEmpty { write = controls.removeFirst() }
        else if let index = snapshots.firstIndex(where: { $0.notBefore <= now }) {
            write = snapshots.remove(at: index)
        } else {
            if let next = snapshots.map(\.notBefore).min() {
                wakeGeneration &+= 1
                let generation = wakeGeneration
                queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: next)) { [weak self] in
                    guard let self, generation == self.wakeGeneration else { return }
                    self.advance()
                }
            }
            return
        }
        guard !write.cancellation.isCancelled else { finish(write, .failure(CancellationError())); return }
        guard matches(write) else { finish(write, .failure(CDCTransportError.staleWrite)); return }
        do { try write.beforeFrame(write.index) }
        catch { finish(write, .failure(error)); return }
        guard matches(write), !write.cancellation.isCancelled else {
            finish(write, .failure(CDCTransportError.staleWrite)); return
        }
        active = write
        write.frameStartedAt = DispatchTime.now().uptimeNanoseconds
        _ = (write.connection as? any CDCWriteTelemetry)?.takeLastWriteMetrics()
        let completion: @Sendable (Result<Void, Error>) -> Void = { [weak self, weak write] result in
            guard let self, let write else { return }
            let completedAt = DispatchTime.now().uptimeNanoseconds
            self.queue.async { self.completedFrame(write, result: result, at: completedAt) }
        }
        if let callback = write.connection as? any CDCCallbackWriter {
            write.physical = callback.enqueueWrite(write.frames[write.index], validation: { [weak self, weak write] in
                guard let self, let write else { return false }
                return self.matches(write)
            }, completion: completion)
        } else {
            write.fallback = Task {
                do { try await write.connection.write(write.frames[write.index]); completion(.success(())) }
                catch { completion(.failure(error)) }
            }
        }
    }

    private func completedFrame(_ write: Write, result: Result<Void, Error>, at now: UInt64) {
        guard active === write else { return }
        active = nil
        let metrics = (write.connection as? any CDCWriteTelemetry)?.takeLastWriteMetrics()
        let failed: Bool
        if case .failure = result { failed = true } else { failed = false }
        let sample = CDCWriteSample(
            bytes: write.frames[write.index].count,
            waitMilliseconds: (write.frameStartedAt - write.queuedAt) / 1_000_000,
            handoffMilliseconds: 0,
            innerMilliseconds: (now - write.frameStartedAt) / 1_000_000,
            resumeMilliseconds: (DispatchTime.now().uptimeNanoseconds - now) / 1_000_000,
            syscallMilliseconds: (metrics?.syscallNanoseconds ?? 0) / 1_000_000,
            sleepMilliseconds: (metrics?.sleepNanoseconds ?? 0) / 1_000_000,
            eagainCount: metrics?.eagainCount ?? 0,
            totalMilliseconds: (now - write.queuedAt) / 1_000_000,
            pendingWrites: count,
            failed: failed
        )
        CDCLinkDiagnostics.shared.recordWrite(sample)
        if failed {
            Self.logger.notice("HostLink write failed bytes=\(sample.bytes) wait_ms=\(sample.waitMilliseconds) io_ms=\(sample.innerMilliseconds)")
        }
        write.physical = nil
        write.fallback = nil
        switch result {
        case .failure:
            finish(write, result)
        case .success:
            write.onFrameWritten(write.index, now)
            write.index += 1
            guard write.index < write.frames.count else { finish(write, .success(())); return }
            let parts = write.delay().components
            let nanoseconds = max(0, Double(parts.seconds) * 1_000_000_000 + Double(parts.attoseconds) / 1_000_000_000)
            write.notBefore = now &+ UInt64(min(nanoseconds, 60_000_000_000))
            write.queuedAt = now
            append(write)
            queue.async { self.advance() }
        }
    }

    private func finish(_ write: Write, _ result: Result<Void, Error>) {
        count -= 1
        write.completion(result)
        advance()
    }

    private func cancel(_ id: UUID) {
        if let active, active.id == id {
            if active.cancellation.stopsAtFrameBoundary { return }
            active.physical?.cancel()
            active.fallback?.cancel()
            return
        }
        if let index = controls.firstIndex(where: { $0.id == id }) {
            finish(controls.remove(at: index), .failure(CancellationError()))
        } else if let index = snapshots.firstIndex(where: { $0.id == id }) {
            finish(snapshots.remove(at: index), .failure(CancellationError()))
        }
    }

    private func transition(to next: CDCWritePermit) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let previous = permitLock.withLock { activePermit }
                let accepted = next.lifecycleEpoch > previous.lifecycleEpoch ||
                    (next.lifecycleEpoch == previous.lifecycleEpoch && next.ownershipEpoch > previous.ownershipEpoch) ||
                    (next.lifecycleEpoch == previous.lifecycleEpoch && next.ownershipEpoch == previous.ownershipEpoch && next.generation >= previous.generation)
                guard accepted else { continuation.resume(returning: false); return }
                // An in-flight write must be marked cancelled before the permit is swapped: the connection-side retry checks cancellation first and the permit second,
                // the other order would make it end randomly with staleWrite instead of CancellationError.
                if next.owner == .disconnected || next.source != previous.source || next.generation != previous.generation {
                    active?.physical?.cancel()
                    active?.fallback?.cancel()
                    active?.cancellation.cancel()
                }
                permitLock.withLock { activePermit = next }
                transitions.append { continuation.resume(returning: true) }
                advance()
            }
        }
    }

    private final class Write: @unchecked Sendable {
        let id = UUID()
        let frames: [Data]
        let connection: any CDCConnection
        let permit: CDCWritePermit
        let priority: CDCWritePriority
        let cancellation: CDCWriteCancellation
        let delay: @Sendable () -> Duration
        let beforeFrame: @Sendable (Int) throws -> Void
        let onFrameWritten: @Sendable (Int, UInt64) -> Void
        let completion: @Sendable (Result<Void, Error>) -> Void
        var index = 0
        var queuedAt = DispatchTime.now().uptimeNanoseconds
        var frameStartedAt: UInt64 = 0
        var notBefore: UInt64 = 0
        var physical: CDCWriteCancellation?
        var fallback: Task<Void, Never>?

        init(frames: [Data], connection: any CDCConnection, permit: CDCWritePermit,
             priority: CDCWritePriority, cancellation: CDCWriteCancellation,
             delay: @escaping @Sendable () -> Duration, beforeFrame: @escaping @Sendable (Int) throws -> Void,
             onFrameWritten: @escaping @Sendable (Int, UInt64) -> Void,
             completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
            self.frames = frames; self.connection = connection; self.permit = permit; self.priority = priority
            self.cancellation = cancellation; self.delay = delay; self.beforeFrame = beforeFrame
            self.onFrameWritten = onFrameWritten; self.completion = completion
        }
    }
}


private final class CDCDisconnectedConnection: @unchecked Sendable {
    static let shared = CDCDisconnectedConnection()
    private init() {}
}
