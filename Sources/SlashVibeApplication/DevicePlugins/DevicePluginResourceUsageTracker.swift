import Foundation
import SlashVibeDomain

/// One tick of readings for the management page: CPU percentage is the difference of cumulative CPU between adjacent ticks; memory is the resident
/// set instantaneous value. nil is always shown as "—" and never faked with 0.
public struct DevicePluginResourceReading: Sendable, Equatable {
    public let cpuPercent: Double?
    public let residentBytes: Int64?

    public init(cpuPercent: Double?, residentBytes: Int64?) {
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
    }
}

/// Plugin process resource differencer (keeps the previous tick's cumulative CPU per pid):
/// each tick the consumer hands in the current pid table and gets each plugin's readings back. A process exit or read failure
/// is returned as no reading and clears the baseline; a pid generation change (restart) and a cumulative value going backwards (the pid reused by the system for another process) both
/// return to first-tick form. The percentage is scaled by the actual elapsed time between ticks, so tick interval jitter or leaving and returning to the page
/// never produces a false spike (docs/modules/PluginHost/overview.md "plugin management page").
public actor DevicePluginResourceUsageTracker {
    private struct Baseline {
        let cpuTimeNanos: UInt64
        let instant: ContinuousClock.Instant
    }

    private let source: any DevicePluginResourceUsageSource
    private let activeProcessorCount: Int
    private let now: @Sendable () -> ContinuousClock.Instant
    private var baselines: [Int32: Baseline] = [:]

    public init(source: any DevicePluginResourceUsageSource,
                activeProcessorCount: Int,
                now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.source = source
        self.activeProcessorCount = activeProcessorCount
        self.now = now
    }

    /// One full sampling tick: pids is the current source of truth of plugin id → process pid, and the returned keys align with it.
    public func sample(pids: [String: Int32]) async -> [String: DevicePluginResourceReading] {
        let instant = now()
        var readings: [String: DevicePluginResourceReading] = [:]
        for (pluginID, pid) in pids {
            do {
                let usage = try source.sample(pid: pid)
                let previous = baselines.updateValue(
                    Baseline(cpuTimeNanos: usage.cpuTimeNanos, instant: instant), forKey: pid)
                readings[pluginID] = DevicePluginResourceReading(
                    cpuPercent: previous.flatMap { baseline in
                        guard usage.cpuTimeNanos >= baseline.cpuTimeNanos else { return nil }
                        return Self.percent(deltaNanos: usage.cpuTimeNanos - baseline.cpuTimeNanos,
                                            from: baseline.instant, to: instant, cores: activeProcessorCount)
                    },
                    residentBytes: usage.residentBytes)
            } catch {
                baselines.removeValue(forKey: pid)
                readings[pluginID] = DevicePluginResourceReading(cpuPercent: nil, residentBytes: nil)
            }
        }
        let live = Set(pids.values)
        baselines = baselines.filter { live.contains($0.key) }
        return readings
    }

    private static func percent(deltaNanos: UInt64,
                                from: ContinuousClock.Instant,
                                to: ContinuousClock.Instant,
                                cores: Int) -> Double? {
        let elapsed = from.duration(to: to)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return nil }
        let percent = Double(deltaNanos) / 1e9 / seconds / Double(cores) * 100
        return min(max(percent, 0), 100)
    }
}
