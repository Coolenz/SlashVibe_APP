import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Real-process acceptance: this process's resident is in bytes, cumulative CPU advances with a busy loop; a pid
/// that is bound to be absent maps to processGone (docs/modules/PluginHost/overview.md"Plugin management page").
@Suite
struct DevicePluginProcResourceSamplerTests {
    @Test(
        .bug(
            id: "proc-pid-rusage-mach-tick-units",
            "ri_user_time/ri_system_time are mach ticks; reading CPU values directly as nanoseconds comes out smaller by a factor of the tick frequency"
        )
    )
    func currentProcessCarriesResidentBytesAndMonotonicCumulativeCpu() async throws {
        let sampler = DevicePluginProcResourceSampler()
        let first = try sampler.sample(pid: getpid())
        #expect(first.residentBytes > 0)

        // Run about 50 ms of user-mode CPU so the cumulative value visibly advances between two samples.
        var spin: UInt64 = 1
        let deadline = Date().addingTimeInterval(0.05)
        while Date() < deadline {
            spin = (spin << 7) ^ 0x9E37_79B9_7F4A_7C15
        }
        if spin == 1 {
            Issue.record("busy loop did not run")
        }

        let second = try sampler.sample(pid: getpid())
        let delta = second.cpuTimeNanos - first.cpuTimeNanos
        #expect(second.cpuTimeNanos >= first.cpuTimeNanos)
        // Unit pinned: the increment after a 50 ms busy loop should reach tens of milliseconds (nanosecond magnitude); when mach ticks are mistaken
        // for nanoseconds the increment is three orders of magnitude smaller, and this catches it.
        #expect(delta > 20_000_000)
    }

    @Test
    func absentPidReportsProcessGone() throws {
        let sampler = DevicePluginProcResourceSampler()
        do {
            _ = try sampler.sample(pid: 400_000)
            Issue.record("expected processGone for an absent pid")
        } catch {
            #expect(error == .processGone)
        }
    }
}
