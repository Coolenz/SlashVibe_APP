import Foundation

/// Display mode on address 2. Under `agent_monitor` the device shows its own dashboard page; under `streaming` the device shows
/// the full-screen image sent over the Vendor interface.
public enum USBDisplayMode: String, Sendable, Equatable, Codable {
    case streaming
    case agentMonitor = "agent_monitor"
}

public enum USBDisplayModeError: Error, Equatable, Sendable {
    /// The reply is a valid control message, but `ok` has no recognizable `mode`.
    case malformed
}

/// `display.mode.read` reads the current mode; `display.mode.set` switches it and returns the new mode on success.
/// Firmware: `display_mode_read` and `display_mode_set` in `components/sv_hostlink/src/control/runtime/ctl1_queries.c`.
public enum USBDisplayModeControl {
    public static let read = USBControlMethod(target: .screen, name: "display.mode.read")
    public static let set = USBControlMethod(target: .screen, name: "display.mode.set")

    /// The parameters of `display.mode.set` have only one member, `mode`.
    public static func args(for mode: USBDisplayMode) -> PluginLinkJSON {
        .object(["mode": .string(mode.rawValue)])
    }

    /// The `ok` objects of both methods have the same shape.
    public static func mode(from fields: [String: PluginLinkJSON]) throws -> USBDisplayMode {
        guard case .string(let name)? = fields["mode"], let mode = USBDisplayMode(rawValue: name) else {
            throw USBDisplayModeError.malformed
        }
        return mode
    }
}
