import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

// MARK: - Test setup

/// A beat-by-beat scripted sampling source: each pid has a column of (cumulative CPU nanoseconds, resident bytes), dequeued in call order;
/// an empty queue means processGone, and after failure is injected the whole beat throws it instead. Sampling is a synchronous requirement, satisfied by a lock-
/// protected class (an actor would bring the isolation region into the protocol implementation).
private final class ScriptedSource: DevicePluginResourceUsageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [Int32: [(cpuTimeNanos: UInt64, residentBytes: Int64)]]
    private var failure: DevicePluginResourceSampleError?

    init(scripts: [Int32: [(cpuTimeNanos: UInt64, residentBytes: Int64)]] = [:]) {
        self.scripts = scripts
    }

    func setFailure(_ error: DevicePluginResourceSampleError?) {
        lock.withLock { failure = error }
    }

    func append(_ script: (cpuTimeNanos: UInt64, residentBytes: Int64), for pid: Int32) {
        lock.withLock { scripts[pid, default: []].append(script) }
    }

    func sample(pid: Int32) throws(DevicePluginResourceSampleError) -> DevicePluginResourceUsage {
        // withLock erases the typed throw into any Error, and typed-throws cannot be recovered: hold the lock manually.
        lock.lock()
        defer { lock.unlock() }
        if let failure {
            throw failure
        }
        guard var queue = scripts[pid], let usage = queue.first else {
            throw .processGone
        }
        queue.removeFirst()
        scripts[pid] = queue
        return DevicePluginResourceUsage(cpuTimeNanos: usage.cpuTimeNanos, residentBytes: usage.residentBytes)
    }
}

/// An advanceable clock: anchored to the real clock and advanced per beat, eliminating real waiting.
private final class ScriptedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock().now

    var current: ContinuousClock.Instant {
        lock.withLock { instant }
    }

    func advance(nanoseconds: Int64) {
        lock.withLock { instant = instant.advanced(by: .nanoseconds(nanoseconds)) }
    }
}

// MARK: - Suite

/// Per-beat behavior of the differencer (docs/modules/PluginHost/overview.md"Plugin management page"):
/// the first beat only establishes a baseline (CPU percentage is nil), the second beat converts by the cumulative difference and the actual elapsed time; process
/// exit, read failure and pid reuse all return to the no-reading form. The clock and sampling source are both injected scripts.
@Suite
struct DevicePluginResourceUsageTrackerTests {
    @Test
    func firstTickSetsBaselineAndSecondTickDiffersAgainstElapsedWallTime() async throws {
        let clock = ScriptedClock()
        let source = ScriptedSource(scripts: [
            7: [(cpuTimeNanos: 1_000_000_000, residentBytes: 4096),
                (cpuTimeNanos: 2_000_000_000, residentBytes: 8192)],
        ])
        let tracker = DevicePluginResourceUsageTracker(source: source, activeProcessorCount: 4, now: { clock.current })

        let first = await tracker.sample(pids: ["a.alpha": 7])
        #expect(first["a.alpha"] == DevicePluginResourceReading(cpuPercent: nil, residentBytes: 4096))

        clock.advance(nanoseconds: 2_000_000_000)
        let second = await tracker.sample(pids: ["a.alpha": 7])
        // 1 s CPU / 2 s wall clock / 4 cores = 12.5%.
        #expect(second["a.alpha"] == DevicePluginResourceReading(cpuPercent: 12.5, residentBytes: 8192))
    }

    @Test(arguments: [DevicePluginResourceSampleError.processGone, .samplingFailed("errno=5")])
    func goneOrFailedTickYieldsNoReadingAndDropsTheBaseline(_ error: DevicePluginResourceSampleError) async throws {
        let clock = ScriptedClock()
        let source = ScriptedSource(scripts: [7: [(cpuTimeNanos: 1_000_000_000, residentBytes: 4096)]])
        let tracker = DevicePluginResourceUsageTracker(source: source, activeProcessorCount: 2, now: { clock.current })
        let first = await tracker.sample(pids: ["a.alpha": 7])
        #expect(first["a.alpha"]?.residentBytes == 4096)

        source.setFailure(error)
        let gone = await tracker.sample(pids: ["a.alpha": 7])
        #expect(gone["a.alpha"] == DevicePluginResourceReading(cpuPercent: nil, residentBytes: nil))

        // The baseline is cleared: the first beat after readability resumes returns to the no-percentage form, and the old baseline is not used to compute a difference.
        source.setFailure(nil)
        source.append((cpuTimeNanos: 3_000_000_000, residentBytes: 1024), for: 7)
        clock.advance(nanoseconds: 1_000_000_000)
        let recovered = await tracker.sample(pids: ["a.alpha": 7])
        #expect(recovered["a.alpha"] == DevicePluginResourceReading(cpuPercent: nil, residentBytes: 1024))

        // The cumulative value goes backward (the pid was reused by the system as another process): likewise returns to the first-beat form, with no percentage.
        source.append((cpuTimeNanos: 1_500_000_000, residentBytes: 2048), for: 7)
        clock.advance(nanoseconds: 1_000_000_000)
        let reused = await tracker.sample(pids: ["a.alpha": 7])
        #expect(reused["a.alpha"] == DevicePluginResourceReading(cpuPercent: nil, residentBytes: 2048))
    }
}
