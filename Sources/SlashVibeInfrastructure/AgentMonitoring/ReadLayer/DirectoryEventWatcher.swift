import CoreServices
import Foundation
import SlashVibeDeviceProtocols

/// FSEvents wrapper (design/read-layer.md "A6 Unified Read Layer"): it only answers "which paths in the directory tree changed",
/// without reading content or parsing — after receiving an event the owner re-reads files itself and delivers an entry snapshot (the driving mode
/// only decides when to read, and the stream shape decides what to deliver).
///
/// Delivery semantics:
/// - Each element of the event stream is a batch of changed paths merged from one callback (FSEvents merges
///   within `latency`); a path may be a file or a subdirectory, and filtering belongs to the owner.
/// - When full reconciliation is needed, the watch root itself is delivered, and the owner uses it to trigger one full reconciliation: the watch root
///   was replaced / removed (WatchRoot), or the system reports this batch of events as incomplete and demands a self-check
///   (MustScanSubDirs, i.e. fseventsd / kernel buffer overflow dropped events).
///
/// The event stream is a subscription method (AsyncStream single-consumer semantics): each `makeEventsStream()`
/// returns an independent new stream, the owner resubscribes every activation round, and deactivation cancels its own subscription. The lifecycle is isomorphic to
/// the repo's other resident components: `activate()` is idempotent; `deactivate()` stops watching (already built subscription streams are kept,
/// silent with no events); `shutdown()` terminates all subscription streams. When the watch root does not exist the stream is still established
/// (producing no events), and after the directory appears it recovers via WatchRoot / reconciliation — availability judgment lives on the
/// owner's read side, not in this wrapper.
public final class DirectoryEventWatcher: @unchecked Sendable {

    private let rootURL: URL
    private let latency: TimeInterval
    private let queue: DispatchQueue
    private let lock = NSLock()
    /// Event subscriber table (read/written under the lock): the registration surface is on any thread, the callback surface is on the FSEvents dispatch queue.
    private let fanout: DirectoryEventFanout
    private var streamRef: FSEventStreamRef?
    private var isStopped = false

    public init(
        rootURL: URL,
        latency: TimeInterval = 0.5,
        queue: DispatchQueue = DispatchQueue(label: "com.slashvibe.readlayer.fsevents", qos: .utility)
    ) {
        self.rootURL = rootURL
        self.latency = latency
        self.queue = queue
        self.fanout = DirectoryEventFanout(lock: lock)
    }

    deinit {
        // Terminal backstop: even if nobody calls shutdown, a callback must not reach a released instance.
        teardownStream()
        lock.lock()
        defer { lock.unlock() }
        fanout.finishAllLocked()
    }

    /// Subscribe to the change event stream: each call returns an independent new stream (no snapshot replay — events are transient signals,
    /// not state). The buffer is bounded: old batches dropped by a slow subscriber are backstopped by the owner's TTL reconciliation (FSEvents
    /// dropped events are already self-healed by TTL reconciliation). After the terminal state, subscription terminates immediately.
    public func makeEventsStream() -> AsyncStream<[URL]> {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else {
            return fanout.finishedStream(bufferingPolicy: .bufferingNewest(256))
        }
        return fanout.subscribeLocked(bufferingPolicy: .bufferingNewest(256))
    }

    /// Start watching. Idempotent. Build the stream while holding the lock; failure wrap-up (`finishSubscribers` takes the lock itself) happens outside the lock.
    public func activate() {
        lock.lock()
        guard streamRef == nil, !isStopped else {
            lock.unlock()
            return
        }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        // FileEvents: deliver paths per file (otherwise only directory granularity); WatchRoot: also calls back when the watch root itself
        // is replaced / deleted. Paths are delivered as a C string array (the classic form, not depending on
        // assumptions about the CFArray memory layout).
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, count, paths, eventFlags, _ in
                guard let info else { return }
                let watcher = Unmanaged<DirectoryEventWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.deliver(count: count, paths: paths, flags: eventFlags)
            },
            &context,
            [rootURL.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            lock.unlock()
            // Do not leave a silent idle spin on creation failure: terminate all subscription streams, and the owner side degrades to TTL reconciliation cadence.
            finishSubscribers()
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            lock.unlock()
            finishSubscribers()
            return
        }
        streamRef = stream
        lock.unlock()
    }

    /// Gate deactivated: stop watching, keeping already built subscription streams for reactivation (silent with no events).
    public func deactivate() {
        teardownStream()
    }

    /// Terminal state: stop watching and terminate all subscription streams.
    public func shutdown() {
        lock.lock()
        let alreadyStopped = isStopped
        isStopped = true
        lock.unlock()
        guard !alreadyStopped else { return }
        teardownStream()
        finishSubscribers()
    }

    /// FSEvents callback (private queue context). rootURL is a let constant; the subscriber table is read
    /// via the lock — the lock holder (teardown) does not block on the dispatch queue, so the callback side taking the lock cannot deadlock.
    private func deliver(
        count: Int,
        paths: UnsafeRawPointer,
        flags: UnsafePointer<FSEventStreamEventFlags>
    ) {
        let cPaths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        var urls: [URL] = []
        var needsFullRescan = false
        for index in 0..<count {
            let eventFlags = flags[index]
            if Self.rescanRequired(forFlags: eventFlags) {
                needsFullRescan = true
            }
            let path = String(cString: cPaths[index])
            urls.append(URL(fileURLWithPath: path))
        }
        if needsFullRescan, !urls.contains(rootURL) {
            urls.append(rootURL)
        }
        guard !urls.isEmpty else { return }

        lock.lock()
        fanout.publishLocked(urls)
        lock.unlock()
    }

    private func finishSubscribers() {
        lock.lock()
        defer { lock.unlock() }
        fanout.finishAllLocked()
    }

    /// Whether this event batch requires the owner to do a full reconciliation: root change (WatchRoot) = the watch root may have been
    /// replaced and the old watch may not cover the new directory; MustScanSubDirs = the system explicitly reports dropped events and this batch
    /// is incomplete. Both can only be recovered deterministically by a full re-read. Pure function, driven directly by tests.
    static func rescanRequired(forFlags eventFlags: FSEventStreamEventFlags) -> Bool {
        let rescanFlags = FSEventStreamEventFlags(
            kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagMustScanSubDirs
        )
        return eventFlags & rescanFlags != 0
    }

    /// Tear down the stream. It must run synchronously on the watch dispatch queue — the callback and the teardown are mutually exclusive on the same serial queue,
    /// guaranteeing that after invalidate no in-flight callback reaches a released instance
    /// (the lifetime precondition of `passUnretained`). The lock must not be held across `queue.sync`: the callback side
    /// deliver also needs the lock, and holding the lock while waiting for the queue would deadlock with a callback waiting for the lock.
    private func teardownStream() {
        lock.lock()
        guard let stream = streamRef else {
            lock.unlock()
            return
        }
        streamRef = nil
        lock.unlock()
        queue.sync {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
