# proc_pid_rusage CPU time fields are mach absolute ticks, undocumented in headers

## Symptom

- Process CPU readings on Apple Silicon are roughly 41.7× too small: for a process busy-looping for 1 second, reading the `ri_user_time + ri_system_time` delta as nanoseconds yields only about 24 ms.
- The code compiles and runs with no errors or warnings; assuming nanoseconds happens to match on Intel Macs (1 ns/tick) and silently under-reports on Apple Silicon.

## Root cause

`rusage_info_v0` returned by `proc_pid_rusage(pid, RUSAGE_INFO_V0, …)` (macOS SDK `sys/resource.h`) declares `ri_user_time` and `ri_system_time` as plain `uint64_t` with no documented unit. Sampling all three counters over the same busy-loop window on Apple Silicon (macOS 26):

| Reference over the same window | Value |
|---|---|
| `clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)` delta | ≈ 995,359,000 ns |
| `getrusage(RUSAGE_SELF)` `ru_utime` delta | ≈ 987,747 µs |
| `ri_user_time` delta | 23,705,924 |

`23,705,924 ÷ 24,000,000 Hz = 0.9877 s`, matching `getrusage`'s microsecond delta — the fields hold mach absolute time ticks, which on Apple Silicon equal `125 / 3 ≈ 41.67 ns` per tick (24 MHz timebase).

## Clues

- Cross-check any undocumented timing field against a known anchor: sample `getrusage(RUSAGE_SELF)` (POSIX `timeval`, always microseconds) alongside the target API over the same busy loop and divide the deltas to recover the unit ratio.
- A ratio near `41.67` (`1000 / 24`) identifies Apple Silicon's 24 MHz mach tick timebase; other architectures or OS versions may use different timebases, so never hardcode the multiplier.

## Rules

- **Convert `rusage_info_v0` CPU time fields to nanoseconds via `mach_timebase_info` (`ticks × numer / denom`).** When a platform's timebase is `1 / 1` the conversion becomes identity, keeping all architectures accurate (`timebase` is constant machine-wide and can be cached once per process, as in `DevicePluginProcResourceSampler.nanosPerTick`).
- **Record the measured platform and cross-check method with any empirical unit finding** rather than treating it as a header contract.
- **Run an anchor cross-check and a magnitude unit test before integrating any new `proc_pid_rusage` or third-party CPU sampler** (see `DevicePluginProcResourceSamplerTests`).

## Related

- Related: [[modules/Plugins/overview#Plugin management page]]
- Implemented by: `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginProcResourceSampler.swift`
- Tests: `Tests/SlashVibeLogicTests/DevicePlugins/DevicePluginProcResourceSamplerTests.swift`
