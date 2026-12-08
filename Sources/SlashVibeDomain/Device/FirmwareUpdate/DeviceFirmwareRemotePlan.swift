import Foundation

/// State of the device-firmware remote-distribution flow (published by the Application-layer DeviceFirmwareRemoteUpdateFlow).
/// Covers only the "manifest ruling + staging download" front section; install progress after the download completes
/// is carried by DeviceFirmwareWorkflowSnapshot (including unified byte progress).
/// The ruling looks only at the manifest and effective versions (reported ?? local record); whether the device is online does not change the ruling —
/// connection state is kept separately in the snapshot's probes.
public enum DeviceFirmwareRemotePlanStatus: Sendable, Equatable {
    case notChecked
    /// The manifest is unavailable (not logged in / offline / never checked): nothing is staged and nothing is installed.
    case manifestUnavailable
    case upToDate
    /// There are outstanding targets (including endpoints that are not connected).
    case update(setID: String, targets: [DeviceFirmwareTarget])
    case requiresAppUpdate(minAppVersion: String)
    case staging
    case staged
    case failed(description: String, retryable: Bool)
}

public struct DeviceFirmwareRemotePlanSnapshot: Sendable, Equatable {
    public var status: DeviceFirmwareRemotePlanStatus = .notChecked
    public var stagedBytes: Int64 = 0
    public var stagedTotalBytes: Int64 = 0
    /// Eligible packages and target versions for this check, kept during staging for progress and retry.
    public var plan: DeviceUpdatePlannedTargets?
    /// The Screen release was excluded before preparing the independent targets.
    public var screenReleaseIssue: String?
    /// The three-endpoint connection snapshot from the most recent page read; background arbitration does not probe the device and keeps the last result.
    /// nil = this process has not yet done an actual read.
    public var probes: DeviceFirmwareProbes?

    public init() {}

    public var isBusy: Bool {
        switch status {
        case .staging: true
        default: false
        }
    }

    /// Installable this time = outstanding ∩ connected. If never actually read, all are treated as not installable.
    public var installableTargets: [DeviceFirmwareTarget] {
        guard case .update(_, let targets) = status, let probes else { return [] }
        return targets.filter { probes.isConnected($0) }
    }
}
