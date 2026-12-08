import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Tail pool implementation of `FileTailSource` (shared by Claude/Codex, design/read-layer.md "Unified read layer").
///
/// Pooling responsibilities (all inside the pool; consumers see only lines):
/// - **One physical read, many derivations**: the same path is read only once per tick, and line increments are dispatched per
///   subscriber start point;
/// - **Each subscriber gets its own requested start point**: the first subscription establishes the tracking cursor; later subscriptions are handled by the relation
///   between the requested offset and the current cursor — behind = a one-time chunked catch-up read of `[requested, cursor)`
///   (sent to that subscriber only; tick fan-out is staged during the catch-up and re-delivered in order after it completes, with no line repeated or missed);
///   ahead = nothing is delivered until the cursor passes the requested line-start offset (the gate cuts batches exactly by line-start byte offset);
///   equal = merged directly into the fan-out; the `FileTailStart.joinAtEnd` sentinel = start from the current end
///   (with no tracking, tracking is built at the file's current length, with stat owned by the pool). `startingAt` must be a line-start
///   byte offset (0 or a locator-resolved value) or that sentinel;
/// - **File vanished means terminated**: the path cannot be opened and truly does not exist → all subscription streams of that path terminate and
///   tracking is cancelled (a compaction rename takes this route, and consumers resubscribe by the manifest stream's new `recordPath`);
/// - **Truncation self-heal**: `TailedFile` has a built-in offset reset to zero for re-reading, lines are replayed as they are, and consumers are idempotent.
///
/// Driving: the unified tick engine wakes `tick()` every 3s (the engine does not know file semantics and only wakes the read).
/// This type has no lifecycle of its own — with no subscriptions the pool is an empty shell and produces no IO.
public final class FileTailPool: FileTailSource, @unchecked Sendable {

    private struct Subscriber {
        let continuation: AsyncStream<FileLineIncrement>.Continuation
        /// Ahead gate: nothing is delivered until the tracking cursor passes this line-start offset (cleared once the first qualifying line arrives).
        var gateOffset: UInt64?
        /// Catch-up staging: while a catch-up read is in progress, tick fan-out is queued first and re-delivered in order after the catch-up completes.
        var heldIncrements: [FileLineIncrement] = []
        var isCatchingUp = false
    }

    private struct Tracking {
        var tailed: TailedFile
        var subscribers: [UUID: Subscriber]
    }

    private static let catchUpChunkBytes: UInt64 = 256 << 10
    /// The concurrency level leaves headroom for the cooperative pool: however busy the catch-up reads are, there must be idle threads left for state streams and other tasks.
    private static var catchUpConcurrencyLimit: Int {
        max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    private let lock = NSLock()
    private let catchUpGate = FileTailCatchUpGate(limit: FileTailPool.catchUpConcurrencyLimit)
    private var tracked: [URL: Tracking] = [:]
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    // MARK: - FileTailSource

    public func increments(
        for fileURL: URL,
        startingAt offset: UInt64
    ) -> AsyncStream<FileLineIncrement> {
        let subscriberID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: FileLineIncrement.self,
            bufferingPolicy: .bufferingNewest(1024)
        )

        // End sentinel: no tracking = build tracking at the current file length (stat is the pool's physical access);
        // existing tracking = merge directly by the current cursor, with no catch-up and no gate.
        let joinsAtEnd = offset == FileTailStart.joinAtEnd

        var catchUpRange: (from: UInt64, to: UInt64)?
        lock.lock()
        if var existing = tracked[fileURL] {
            let cursor = existing.tailed.offset
            if joinsAtEnd {
                // Merge by cursor
            } else if offset < cursor {
                catchUpRange = (offset, cursor)
            } else if offset > cursor {
                SlashVibeLog.log(
                    "tailPool gated join path=\(fileURL.lastPathComponent) requestedOffset=\(offset) cursor=\(cursor)",
                    category: .agent,
                    level: .debug
                )
            }
            existing.subscribers[subscriberID] = Subscriber(
                continuation: continuation,
                gateOffset: (!joinsAtEnd && offset > cursor) ? offset : nil,
                isCatchingUp: catchUpRange != nil
            )
            tracked[fileURL] = existing
        } else {
            let startOffset = joinsAtEnd ? currentFileSize(fileURL) : offset
            tracked[fileURL] = Tracking(
                tailed: TailedFile(url: fileURL, startOffset: startOffset),
                subscribers: [subscriberID: Subscriber(continuation: continuation)]
            )
        }
        lock.unlock()

        if let range = catchUpRange {
            startCatchUp(
                subscriberID: subscriberID,
                fileURL: fileURL,
                from: range.from,
                to: range.to
            )
        }
        continuation.onTermination = { [weak self] _ in
            self?.removeSubscriber(subscriberID, from: fileURL)
        }
        return stream
    }

    /// One read round: every tracked file is read once, and line increments are dispatched by subscriber start points. Woken by the engine every 3s; driven directly by tests.
    public func tick() {
        lock.lock()
        // Collect the paths to terminate first, to avoid mutating the dictionary during iteration.
        var finishedPaths: [URL] = []
        var readBatches: [(URL, [TailedLine])] = []
        for (url, tracking) in tracked {
            if !fileManager.fileExists(atPath: url.path) {
                finishedPaths.append(url)
                continue
            }
            var updated = tracking
            let lines: [TailedLine]
            do {
                lines = try updated.tailed.readNewLines()
            } catch {
                // The file cannot be opened or positioned. Its subscribers stay: the next round reads again from the cursor
                // this file kept, and a path that has vanished in the meantime ends on that round.
                SlashVibeLog.log(
                    "tailPool readFailed file=\(url.lastPathComponent) reason=\(error.localizedDescription)",
                    category: .agent,
                    level: .warning
                )
                lines = []
            }
            tracked[url] = updated
            if !lines.isEmpty {
                readBatches.append((url, lines))
            }
        }

        for (url, lines) in readBatches {
            guard var tracking = tracked[url] else { continue }
            for (id, subscriber) in tracking.subscribers {
                if subscriber.isCatchingUp {
                    tracking.subscribers[id]?.heldIncrements.append(
                        FileLineIncrement(fileURL: url, lines: lines.map(\.text))
                    )
                } else if let gate = subscriber.gateOffset {
                    let eligible = lines.filter { $0.startOffset >= gate }.map(\.text)
                    if !eligible.isEmpty {
                        tracking.subscribers[id]?.gateOffset = nil
                        subscriber.continuation.yield(
                            FileLineIncrement(fileURL: url, lines: eligible)
                        )
                    }
                } else {
                    subscriber.continuation.yield(
                        FileLineIncrement(fileURL: url, lines: lines.map(\.text))
                    )
                }
            }
            tracked[url] = tracking
        }

        var vanishedSubscribers: [Subscriber] = []
        for url in finishedPaths {
            if let subscribers = tracked[url]?.subscribers {
                vanishedSubscribers.append(contentsOf: subscribers.values)
            }
            tracked[url] = nil
        }
        lock.unlock()

        // finish() must be outside the lock: it synchronously calls back onTermination → removeSubscriber,
        // and a finish inside the lock would deadlock with itself.
        for subscriber in vanishedSubscribers {
            subscriber.continuation.finish()
        }
        for url in finishedPaths {
            SlashVibeLog.log(
                "tailPool pathGone file=\(url.lastPathComponent)",
                category: .agent,
                level: .debug
            )
        }
    }

    /// Currently tracked paths (for diagnostics).
    public var trackedPaths: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return Array(tracked.keys)
    }

    // MARK: - Catch-up read

    /// One-time chunked catch-up read for a lagging subscriber: `[from, to)` is sent to that subscriber only. During the catch-up that subscriber's
    /// tick fan-out goes into a staging queue and is re-delivered in order after completion — no line repeated or missed, and the order matches the file.
    /// The catch-up streams in 256 KiB chunks, so memory does not grow with file size; a partial line crossing a chunk stays in `carry`
    /// and is joined with the next chunk, so a chunk boundary never cuts a line. The executor is yielded between chunks to avoid pinning
    /// cooperative threads for long; concurrency is limited by the gate to the level of "leaving headroom for the cooperative pool".
    private func startCatchUp(
        subscriberID: UUID,
        fileURL: URL,
        from: UInt64,
        to: UInt64
    ) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.catchUpGate.acquire()
            await self.runCatchUp(
                subscriberID: subscriberID,
                fileURL: fileURL,
                from: from,
                to: to
            )
            await self.catchUpGate.release()
        }
    }

    private func runCatchUp(
        subscriberID: UUID,
        fileURL: URL,
        from: UInt64,
        to: UInt64
    ) async {
        defer { finishCatchUp(subscriberID: subscriberID, fileURL: fileURL) }
        guard from < to, hasSubscriber(subscriberID, fileURL: fileURL) else { return }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: from)
        } catch {
            return
        }

        var offset = from
        var carry = Data()
        while offset < to {
            guard hasSubscriber(subscriberID, fileURL: fileURL) else { return }
            let readEnd = min(offset + Self.catchUpChunkBytes, to)
            let remaining = Int(readEnd - offset)
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: remaining)
            } catch {
                return
            }
            guard let data = chunk, !data.isEmpty else {
                // File truncated or early EOF: abandon the remaining range, and later content goes through the live fan-out.
                return
            }
            offset += UInt64(data.count)
            carry.append(data)
            var lines: [String] = []
            var cursor = 0
            while let nlIndex = carry[cursor...].firstIndex(of: 0x0A) {
                let lineData = carry[cursor..<nlIndex]
                cursor = nlIndex + 1
                if let line = String(data: lineData, encoding: .utf8) {
                    lines.append(line)
                }
            }
            carry = Data(carry[cursor...])
            if !lines.isEmpty {
                deliverCatchUp(subscriberID: subscriberID, fileURL: fileURL, lines: lines)
            }
            await Task.yield()
        }
    }

    private func hasSubscriber(_ subscriberID: UUID, fileURL: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return tracked[fileURL]?.subscribers[subscriberID] != nil
    }

    private func deliverCatchUp(subscriberID: UUID, fileURL: URL, lines: [String]) {
        lock.lock()
        defer { lock.unlock() }
        tracked[fileURL]?.subscribers[subscriberID]?.continuation.yield(
            FileLineIncrement(fileURL: fileURL, lines: lines)
        )
    }

    /// Catch-up wrap-up: clear the catch-up state and re-deliver the staged fan-out in order. Mutually exclusive with the tick's fan-out under the same lock,
    /// with the order kept as "catch-up lines → staged lines → later live lines".
    private func finishCatchUp(subscriberID: UUID, fileURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard var subscriber = tracked[fileURL]?.subscribers[subscriberID] else { return }
        subscriber.isCatchingUp = false
        let held = subscriber.heldIncrements
        subscriber.heldIncrements = []
        tracked[fileURL]?.subscribers[subscriberID] = subscriber
        for increment in held {
            subscriber.continuation.yield(increment)
        }
    }

    // MARK: - Private

    /// Current file byte length; when stat fails (not yet existing, etc.) fall back to 0 — a vanished path is handled by tick termination.
    private func currentFileSize(_ url: URL) -> UInt64 {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else {
            return 0
        }
        return size.uint64Value
    }

    private func removeSubscriber(_ subscriberID: UUID, from url: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard var tracking = tracked[url] else { return }
        tracking.subscribers[subscriberID] = nil
        if tracking.subscribers.isEmpty {
            tracked[url] = nil
        } else {
            tracked[url] = tracking
        }
    }
}

/// Catch-up concurrency gate: waiters suspend with a continuation and do not occupy threads.
private actor FileTailCatchUpGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty {
            active = max(0, active - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }
}
