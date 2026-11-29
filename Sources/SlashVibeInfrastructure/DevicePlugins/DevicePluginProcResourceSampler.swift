import Darwin
import Foundation
import SlashVibeDomain

/// Plugin process resource sampling implemented with proc_pid_rusage (macOS OS adapter): RUSAGE_INFO_V0
/// is one syscall, with no authorization needed for same-user processes. The failure criteria use the same mechanics as `ProcessStartTime.query`:
/// a complete structure = read; errno==ESRCH = the process has exited; everything else = unreadable.
public struct DevicePluginProcResourceSampler: DevicePluginResourceUsageSource {
    public init() {}

    public func sample(pid: Int32) throws(DevicePluginResourceSampleError) -> DevicePluginResourceUsage {
        var info = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pid_rusage(pid, RUSAGE_INFO_V0,
                            UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: rusage_info_t?.self))
        }
        guard result == 0 else {
            throw errno == ESRCH
                ? DevicePluginResourceSampleError.processGone
                : DevicePluginResourceSampleError.samplingFailed("proc_pid_rusage errno=\(errno)")
        }
        return DevicePluginResourceUsage(
            cpuTimeNanos: Self.machToNanos(info.ri_user_time + info.ri_system_time),
            residentBytes: Int64(clamping: info.ri_resident_size))
    }

    /// The SDK header (sys/resource.h rusage_info_v0) gives no unit for ri_user_time / ri_system_time;
    /// a local cross-check (sampling in sync with the getrusage(RUSAGE_SELF) microsecond value and the process CPUTIME)
    /// shows they are actually mach absolute time ticks, which must be converted through the timebase; reading them directly as nanoseconds would be off by a tick-frequency
    /// factor. The timebase is constant machine-wide, read once per process.
    private static let nanosPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom)
    }()

    private static func machToNanos(_ ticks: UInt64) -> UInt64 {
        UInt64((Double(ticks) * nanosPerTick).rounded())
    }
}
