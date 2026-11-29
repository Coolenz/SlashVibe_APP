import Foundation
import OSLog
import SlashVibeDeviceProtocols

public enum CDCConnectionCloseCause: String, Sendable, Equatable {
    case explicitClose = "explicit_close"
    case endOfStream = "eof"
    case readError = "read_error"
    case writeError = "write_error"
    case receiveBufferOverflow = "receive_buffer_overflow"
    case cancelled = "cancelled"
    case deinitialized = "deinit"
}

public struct CDCWriteMetrics: Sendable, Equatable {
    public let startedAtNanoseconds: UInt64
    public let finishedAtNanoseconds: UInt64
    public let syscallNanoseconds: UInt64
    public let sleepNanoseconds: UInt64
    public let eagainCount: Int
    public let byteCount: Int

    public init(
        startedAtNanoseconds: UInt64,
        finishedAtNanoseconds: UInt64,
        syscallNanoseconds: UInt64,
        sleepNanoseconds: UInt64,
        eagainCount: Int,
        byteCount: Int
    ) {
        self.startedAtNanoseconds = startedAtNanoseconds
        self.finishedAtNanoseconds = finishedAtNanoseconds
        self.syscallNanoseconds = syscallNanoseconds
        self.sleepNanoseconds = sleepNanoseconds
        self.eagainCount = eagainCount
        self.byteCount = byteCount
    }
}

struct CDCWriteSample: Sendable, Equatable {
    let bytes: Int
    let waitMilliseconds: UInt64
    let handoffMilliseconds: UInt64
    let innerMilliseconds: UInt64
    let resumeMilliseconds: UInt64
    let syscallMilliseconds: UInt64
    let sleepMilliseconds: UInt64
    let eagainCount: Int
    let totalMilliseconds: UInt64
    let pendingWrites: Int
    let failed: Bool
}

enum CDCLinkFailureCause: String, Sendable {
    case handshakeTimeout = "handshake_timeout"
    case streamEnded = "stream_ended"
    case notConnected = "not_connected"
    case other

    init(reason: String) {
        if reason.hasPrefix("Screen handshake timed out") {
            self = .handshakeTimeout
        } else if reason.hasPrefix("CDC serial stream") {
            self = .streamEnded
        } else if reason.contains("not connected") {
            self = .notConnected
        } else {
            self = .other
        }
    }
}

/// Session-level metering and pool-health probes for the Screen link.
///
/// Records only values and enums, not card body text; all log fields are `.public`,
/// so they can still be collected by `log stream` under release.
public final class CDCLinkDiagnostics: @unchecked Sendable {
    public static let shared = CDCLinkDiagnostics()

    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "screenTransport")

    private let lock = NSLock()
    private let watchdogQueue = DispatchQueue(
        label: "com.slashvibe.screenLink.watchdog",
        qos: .userInitiated
    )

    private var generation: UInt64 = 0
    private var maxWriteTotalMilliseconds: UInt64 = 0
    private var maxWriteWaitMilliseconds: UInt64 = 0
    private var maxWriteHandoffMilliseconds: UInt64 = 0
    private var maxWriteInnerMilliseconds: UInt64 = 0
    private var maxWriteResumeMilliseconds: UInt64 = 0
    var maxPoolStallMilliseconds: UInt64 = 0
    private var nackCount = 0
    private var writeFailureCount = 0

    private var lastPoolTick: UInt64 = 0
    private var lastWatchdogTick: UInt64 = 0
    var poolStallActive = false
    private var poolStallStartedAt: UInt64 = 0

    /// Periodic percentile window (write breakdown + input end-to-end). Write samples keep only a bounded recent set,
    /// input samples are raw cross-clock differences (host uptime − device event time), and before outputting percentiles they are normalized by
    /// the window minimum, canceling the unknown fixed offset between the two clocks.
    private var writeWindow: [CDCWriteSample] = []
    private var inputWindow: [UInt64] = []
    private static let writeWindowLimit = 600
    private static let inputWindowLimit = 256
    private var lastStatsUptime: UInt64 = 0
    private static let statsIntervalNanoseconds: UInt64 = 5_000_000_000

    private var watchdogTimer: DispatchSourceTimer?
    private var heartbeatTask: Task<Void, Never>?

    private let nowProvider: () -> UInt64

    init(nowProvider: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.nowProvider = nowProvider
    }

    func begin(generation: UInt64) {
        lock.withLock {
            self.generation = generation
            maxWriteTotalMilliseconds = 0
            maxWriteWaitMilliseconds = 0
            maxWriteHandoffMilliseconds = 0
            maxWriteInnerMilliseconds = 0
            maxWriteResumeMilliseconds = 0
            maxPoolStallMilliseconds = 0
            nackCount = 0
            writeFailureCount = 0
            writeWindow.removeAll(keepingCapacity: true)
            inputWindow.removeAll(keepingCapacity: true)
            lastStatsUptime = 0
        }
    }

    func recordWrite(_ sample: CDCWriteSample) {
        lock.withLock {
            maxWriteTotalMilliseconds = max(maxWriteTotalMilliseconds, sample.totalMilliseconds)
            maxWriteWaitMilliseconds = max(maxWriteWaitMilliseconds, sample.waitMilliseconds)
            maxWriteHandoffMilliseconds = max(maxWriteHandoffMilliseconds, sample.handoffMilliseconds)
            maxWriteInnerMilliseconds = max(maxWriteInnerMilliseconds, sample.innerMilliseconds)
            maxWriteResumeMilliseconds = max(maxWriteResumeMilliseconds, sample.resumeMilliseconds)
            if sample.failed { writeFailureCount += 1 }
            writeWindow.append(sample)
            if writeWindow.count > Self.writeWindowLimit {
                writeWindow.removeFirst(writeWindow.count - Self.writeWindowLimit)
            }
        }
    }

    /// Input end-to-end sample: host arrival time − device event time (raw cross-clock difference).
    /// When the device clock is ahead of the host uptime (host just restarted, device online for a long time) the difference is meaningless,
    /// and the sample is discarded — under that deployment the input percentiles are unavailable, and a count of 0 can be seen from the output.
    func recordInputEvent(deviceEventMilliseconds: UInt64) {
        guard deviceEventMilliseconds > 0 else { return }
        let nowMilliseconds = nowProvider() / 1_000_000
        guard nowMilliseconds > deviceEventMilliseconds else { return }
        lock.withLock {
            inputWindow.append(nowMilliseconds - deviceEventMilliseconds)
            if inputWindow.count > Self.inputWindowLimit {
                inputWindow.removeFirst(inputWindow.count - Self.inputWindowLimit)
            }
        }
    }

    func recordNack() {
        lock.withLock { nackCount += 1 }
    }

    func incident(cause: CDCLinkFailureCause, reason: String) {
        let now = nowProvider()
        let summary = lock.withLock { () -> (
            generation: UInt64,
            maxWriteTotal: UInt64,
            maxWriteWait: UInt64,
            maxWriteHandoff: UInt64,
            maxWriteInner: UInt64,
            maxWriteResume: UInt64,
            maxPoolStall: UInt64,
            nacks: Int,
            writeFailures: Int
        ) in
            var poolStall = maxPoolStallMilliseconds
            if poolStallActive, now >= poolStallStartedAt {
                poolStall = max(poolStall, (now - poolStallStartedAt) / 1_000_000)
            }
            return (
                generation,
                maxWriteTotalMilliseconds,
                maxWriteWaitMilliseconds,
                maxWriteHandoffMilliseconds,
                maxWriteInnerMilliseconds,
                maxWriteResumeMilliseconds,
                poolStall,
                nackCount,
                writeFailureCount
            )
        }
        Self.logger.notice(
            "Screen link incident gen=\(summary.generation) cause=\(cause.rawValue, privacy: .public) max_write_total_ms=\(summary.maxWriteTotal) max_write_wait_ms=\(summary.maxWriteWait) max_write_handoff_ms=\(summary.maxWriteHandoff) max_write_inner_ms=\(summary.maxWriteInner) max_write_resume_ms=\(summary.maxWriteResume) pool_stall_ms=\(summary.maxPoolStall) nacks=\(summary.nacks) write_failures=\(summary.writeFailures) reason=\"\(reason, privacy: .public)\""
        )
        begin(generation: summary.generation)
    }

    func startWatchdog() {
        lock.lock()
        let alreadyRunning = watchdogTimer != nil
        lock.unlock()
        guard !alreadyRunning else { return }

        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(250),
            repeating: .milliseconds(250),
            leeway: .milliseconds(50)
        )
        timer.setEventHandler { [weak self] in self?.evaluateWatchdog() }

        lock.lock()
        guard watchdogTimer == nil else {
            lock.unlock()
            timer.cancel()
            return
        }
        watchdogTimer = timer
        lastWatchdogTick = 0
        // heartbeatTask must be assigned inside the lock: creating it outside the lock would race with stopWatchdog and leak a heartbeat task that cannot be stopped.
        heartbeatTask = Task.detached(priority: .medium) { [weak self] in
            while !Task.isCancelled {
                self?.notePoolTick()
                do {
                    try await Task.sleep(for: .milliseconds(100))
                } catch {
                    return
                }
            }
        }
        lock.unlock()
        timer.resume()
    }

    func stopWatchdog() {
        let stopped = lock.withLock { () -> (DispatchSourceTimer?, Task<Void, Never>?) in
            defer {
                watchdogTimer = nil
                heartbeatTask = nil
                lastPoolTick = 0
                lastWatchdogTick = 0
                poolStallActive = false
            }
            return (watchdogTimer, heartbeatTask)
        }
        stopped.0?.cancel()
        stopped.1?.cancel()
    }

    func notePoolTick() {
        lock.withLock { lastPoolTick = nowProvider() }
    }

    func evaluateWatchdog() {
        emitStatsIfNeeded()
        var processGap: UInt64 = 0
        var poolGap: UInt64 = 0
        var stallEnded: UInt64?
        var stallBegan: UInt64?
        lock.withLock {
            // now must be sampled inside the lock: in the window of reading the clock first and waiting for the lock afterwards, the heartbeat may write a newer
            // lastPoolTick, and the later subtraction would become past minus future. Clock readings across samples are not guaranteed to be totally ordered,
            // and an inversion is always counted as a 0 interval.
            let now = nowProvider()
            let previousWatchdog = lastWatchdogTick
            lastWatchdogTick = now
            guard previousWatchdog != 0, lastPoolTick != 0 else { return }
            processGap = previousWatchdog <= now ? (now - previousWatchdog) / 1_000_000 : 0
            if processGap >= 750 {
                // Its own timer is also late: the whole process was suspended, so do not count it as pool starvation.
                return
            }
            poolGap = lastPoolTick <= now ? (now - lastPoolTick) / 1_000_000 : 0
            if poolGap >= 1_000 {
                if !poolStallActive {
                    poolStallActive = true
                    poolStallStartedAt = lastPoolTick
                    stallBegan = poolGap
                }
            } else if poolStallActive {
                poolStallActive = false
                let duration = poolStallStartedAt <= now ? (now - poolStallStartedAt) / 1_000_000 : 0
                maxPoolStallMilliseconds = max(maxPoolStallMilliseconds, duration)
                stallEnded = duration
            }
        }
        if processGap >= 750 {
            Self.logger.notice("ScreenLink process stall gap_ms=\(processGap)")
        }
        if let stallBegan {
            Self.logger.notice(
                "ScreenLink pool stall begin gap_ms=\(stallBegan) catchups=\(BackgroundWorkGauge.catchUpCount) blocking_reads=\(BackgroundWorkGauge.blockingReadCount) longest_read_ms=\(BackgroundWorkGauge.longestBlockingReadMilliseconds)"
            )
        }
        if let stallEnded {
            Self.logger.notice("ScreenLink pool stall end duration_ms=\(stallEnded)")
        }
    }

    // MARK: - Periodic percentile output

    /// p50/p99 of the write breakdown and input end-to-end within the window. Nearest-rank percentile (ceil(p·n)-th second);
    /// input first subtracts the window minimum for normalization (minimum ≈ fixed offset between the two clocks + the fastest real latency in this window).
    private func emitStatsIfNeeded() {
        let now = nowProvider()
        let writes: [CDCWriteSample]?
        let inputs: [UInt64]?
        lock.lock()
        defer { lock.unlock() }
        if lastStatsUptime == 0 {
            lastStatsUptime = now
            return
        }
        if now > lastStatsUptime,
           now - lastStatsUptime >= Self.statsIntervalNanoseconds,
           !writeWindow.isEmpty || !inputWindow.isEmpty {
            lastStatsUptime = now
            writes = writeWindow
            inputs = inputWindow
            writeWindow.removeAll(keepingCapacity: true)
            inputWindow.removeAll(keepingCapacity: true)
        } else {
            writes = nil
            inputs = nil
        }
        guard let writes, let inputs else { return }

        if !writes.isEmpty {
            let totals = writes.map(\.totalMilliseconds).sorted()
            let waits = writes.map(\.waitMilliseconds).sorted()
            let inners = writes.map(\.innerMilliseconds).sorted()
            let resumes = writes.map(\.resumeMilliseconds).sorted()
            let syscalls = writes.map(\.syscallMilliseconds).sorted()
            let failures = writes.filter(\.failed).count
            let eagain = writes.reduce(0) { $0 + $1.eagainCount }
            Self.logger.info(
                "HostLink write stats writes=\(writes.count, privacy: .public) failures=\(failures, privacy: .public) p50_wait_ms=\(Self.percentile(waits, 0.5), privacy: .public) p99_wait_ms=\(Self.percentile(waits, 0.99), privacy: .public) p50_io_ms=\(Self.percentile(inners, 0.5), privacy: .public) p99_io_ms=\(Self.percentile(inners, 0.99), privacy: .public) p99_resume_ms=\(Self.percentile(resumes, 0.99), privacy: .public) p99_syscall_ms=\(Self.percentile(syscalls, 0.99), privacy: .public) eagain=\(eagain, privacy: .public) p50_total_ms=\(Self.percentile(totals, 0.5), privacy: .public) p99_total_ms=\(Self.percentile(totals, 0.99), privacy: .public) max_total_ms=\(totals.last ?? 0, privacy: .public)"
            )
        }
        if !inputs.isEmpty {
            let sortedInputs = inputs.sorted()
            let floor = sortedInputs.first ?? 0
            let normalized = sortedInputs.map { $0 - floor }
            Self.logger.info(
                "HostLink input stats inputs=\(inputs.count, privacy: .public) floor_ms=\(floor, privacy: .public) p50_ms=\(Self.percentile(normalized, 0.5), privacy: .public) p99_ms=\(Self.percentile(normalized, 0.99), privacy: .public)"
            )
        }
    }

    private static func percentile(_ sortedAsc: [UInt64], _ fraction: Double) -> UInt64 {
        guard !sortedAsc.isEmpty else { return 0 }
        let rank = Int((fraction * Double(sortedAsc.count)).rounded(.up))
        return sortedAsc[max(0, min(rank - 1, sortedAsc.count - 1))]
    }

    /// Only for @testable assertions on the window content.
    var inputWindowForTesting: [UInt64] {
        lock.withLock { inputWindow }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
