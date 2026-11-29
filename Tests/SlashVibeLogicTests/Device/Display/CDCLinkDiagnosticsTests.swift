import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct CDCLinkDiagnosticsTests {
    final class ManualClock {
        private let lock = NSLock()
        private var current: UInt64

        init(startNanoseconds: UInt64) {
            current = startNanoseconds
        }

        func set(_ nanoseconds: UInt64) {
            lock.withLock { current = nanoseconds }
        }

        var now: UInt64 {
            lock.withLock { current }
        }
    }

    private static let millisecond: UInt64 = 1_000_000

    @Test
    func poolTickNewerThanWatchdogSampleIsSaturatedToZeroGap() {
        let clock = ManualClock(startNanoseconds: 0)
        let diagnostics = CDCLinkDiagnostics(nowProvider: { clock.now })

        // The first evaluation only establishes the lastWatchdogTick baseline (previous is 0, so it returns early).
        clock.set(100 * Self.millisecond)
        diagnostics.evaluateWatchdog()

        // The watchdog sample lands before the heartbeat tick (clock inversion): an inversion must count as a 0 interval,
        // and must not run into unsigned-subtraction underflow.
        clock.set(300 * Self.millisecond)
        diagnostics.notePoolTick()
        clock.set(250 * Self.millisecond)
        diagnostics.evaluateWatchdog()
        #expect(!diagnostics.poolStallActive)

        // An inverted sample does not pollute later decisions: a 600ms interval still does not trigger pool starvation.
        clock.set(900 * Self.millisecond)
        diagnostics.evaluateWatchdog()
        #expect(!diagnostics.poolStallActive)

        // More than 1s since the last heartbeat (300ms): enters stall, with the start traced back to the heartbeat time.
        clock.set(1_350 * Self.millisecond)
        diagnostics.evaluateWatchdog()
        #expect(diagnostics.poolStallActive)

        // After the heartbeat recovers the stall ends, with the duration counted from the 300ms heartbeat to the 1400ms evaluation.
        clock.set(1_360 * Self.millisecond)
        diagnostics.notePoolTick()
        clock.set(1_400 * Self.millisecond)
        diagnostics.evaluateWatchdog()
        #expect(!diagnostics.poolStallActive)
        #expect(diagnostics.maxPoolStallMilliseconds == 1_100)
    }

    @Test
    func inputSampleWithDeviceClockAheadOfHostUptimeIsDropped() {
        let clock = ManualClock(startNanoseconds: 1_000 * Self.millisecond)
        let diagnostics = CDCLinkDiagnostics(nowProvider: { clock.now })

        // The device event time (999_999ms) is later than the host uptime (1_000ms): cross-clock inversion, the sample is discarded.
        diagnostics.recordInputEvent(deviceEventMilliseconds: 999_999)
        // 0 means the payload carries no time: likewise not entered into the window.
        diagnostics.recordInputEvent(deviceEventMilliseconds: 0)

        clock.set(6_200 * Self.millisecond)
        let inputs = diagnostics.inputWindowForTesting
        #expect(inputs.isEmpty)
    }
}
