import Foundation

/// Display surface notices from host → plugin (Domain shape). The coordinator only sees this shape; the wire (PluginLink
/// JSON op) mapping lives at the Infrastructure boundary: the connection server port is declared in Domain and cannot reference
/// upper-layer wire types (DeviceProtocols depends on Domain).
/// The rawValue of the reason enums is the wire string (plugin-link-v1 "Message catalog" closed set),
/// and the wire payloads reuse these enums directly.
public enum DevicePluginDisplayNotice: Equatable, Sendable {
    case started(parameters: DevicePluginDisplayParameters, fps: Int)
    case startDenied(DevicePluginDisplayStartDeniedReason)
    case stopped(DevicePluginDisplayStoppedReason)
    case frameRejected(DevicePluginFrameRejectionReason)
}

/// Closed set of displayStartDenied reasons: business rejection, connection stays.
public enum DevicePluginDisplayStartDeniedReason: String, CaseIterable, Equatable, Sendable, Codable {
    /// Display and input source already have a holder.
    case busy
    /// Device not connected or in maintenance.
    case deviceUnavailable
}

/// Closed set of displayStopped reasons: each activated session sends a terminal state only once.
public enum DevicePluginDisplayStoppedReason: String, CaseIterable, Equatable, Sendable, Codable {
    /// Acknowledgement of the plugin's displayStop voluntarily yielding.
    case pluginRequested
    /// Device disconnected or in maintenance.
    case deviceUnavailable
    /// The host switched the display source away: the user pressed KEY4 to switch to another source, the device is still usable.
    case switched
    /// Before the host exits.
    case hostStopping
}

/// Closed set of frame structure rejection reasons: reported to the party that can fix it (a bad payload gets a payload-level report, the session is not torn down).
public enum DevicePluginFrameRejectionReason: String, Equatable, Sendable, Codable {
    /// Exceeds maxFrameBytes of displayStarted.
    case tooLarge
    /// SOI/EOI/SOF0 missing, or trailing bytes after EOI.
    case malformed
    /// Contains SOF2 (progressive).
    case progressive
    /// SOF frame size does not match width/height of displayStarted.
    case sizeMismatch
    /// `displayView` component tree invalid: unknown component, image path out of bounds, or component tree limit exceeded.
    case invalidView
}
