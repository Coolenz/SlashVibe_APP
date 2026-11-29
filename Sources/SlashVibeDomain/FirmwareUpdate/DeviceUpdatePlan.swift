import Foundation

/// Planning result. When blocked by a gate it returns the corresponding result directly and does not silently look for a second-best combination —
/// falling back would pin the device permanently at an intermediate version and hide the fact that "contacting support is needed".
public enum DeviceUpdatePlan: Sendable, Equatable {
    /// Every declared endpoint is confirmed ≥ the manifest version; there is no outstanding debt.
    case upToDate
    /// Set of outstanding targets (unordered) + source combination id. Outstanding debt is independent of connection state: outstanding endpoints that are not connected
    /// remain in the set, and the execution layer decides by connection snapshot which to install this time.
    case update(setID: String, targets: DeviceUpdatePlannedTargets)
    /// The combination's threshold is higher than the current App — update the software first.
    case requiresAppUpdate(minAppVersion: String)
}
