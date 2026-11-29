import Foundation

/// One sample of plugin process resource usage: CPU is the cumulative value since the process was born (differencing and percentages belong
/// to the consumer), memory is the instantaneous resident-set value.
public struct DevicePluginResourceUsage: Sendable, Equatable {
    public let cpuTimeNanos: UInt64
    public let residentBytes: Int64

    public init(cpuTimeNanos: UInt64, residentBytes: Int64) {
        self.cpuTimeNanos = cpuTimeNanos
        self.residentBytes = residentBytes
    }
}

/// Classification of resource sampling failures: a process that has already exited (no such pid) is the normal end of a plugin lifecycle; other
/// unreadable failures are indistinguishable from a nonexistent process. Both kinds of consumers treat it as no reading.
public enum DevicePluginResourceSampleError: Error, Sendable, Equatable {
    case processGone
    case samplingFailed(String)
}

/// Plugin process resource sampling port: read-only by pid, no side effects. Plugin processes are all spawned by the host under the same user, so sampling needs no authorization; cross-user and system processes
/// are out of the plugin scenario.
public protocol DevicePluginResourceUsageSource: Sendable {
    func sample(pid: Int32) throws(DevicePluginResourceSampleError) -> DevicePluginResourceUsage
}
