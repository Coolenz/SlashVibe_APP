import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Presentation of a single target in the version area.
public enum FirmwareTargetReadout: Hashable, Sendable {
    /// Not yet live-read in this process (or P4 is offline, so it cannot be probed).
    case notProbed
    case notConnected
    /// Connected but the device did not report a parseable version.
    case versionUnknown
    case version(String)
}
