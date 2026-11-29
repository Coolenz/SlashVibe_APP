import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Service surface of the plugin display session: the IPC server's `pluginDisplay.*` ops land here, and the implementation holds
/// the in-session truth (device display mode, frame number) and the Vendor bulk connection.
public protocol PluginDisplaySessionLifecycle: Sendable {
    /// Activate the session: returns only after the device enters streaming, and full-screen images are accepted only after that. It throws if the device is not in the loop, in maintenance, or
    /// the device did not complete the switch.
    func startSession() async throws
    /// The frame has passed the host-side JPEG structure check; it returns once written (or the write fails), without waiting for the device to present it.
    func submitFrame(jpeg: Data) async throws
    /// Teardown: reject new frames, wait for in-flight writes to finish, then switch the device back to the dashboard page. An idempotent no-op when not activated.
    /// When the switch gets no device confirmation only a log is written: the host's session ends anyway, and on reconnect the handshake reads back the mode and takes the picture back.
    func stopSession() async
}

/// Errors during a plugin display session. Only the case name is forwarded over IPC; details are in the device runtime's logs.
public enum PluginDisplaySessionError: Error, Equatable, Sendable {
    /// The device's display mode did not reach the target.
    case displayMode(DisplayModeTransitionError)
    /// The Vendor interface cannot be opened, or writing the full-screen image failed.
    case bulk(PluginDisplayBulkError)
    /// The full-screen image violates the Vendor streaming constraints. Only this frame is rejected, and the session stays.
    case frameRejected(USBDisplayStreamFrame.EncodeError)
    /// A frame was submitted while the session was not activated or was tearing down, or the session was activated again while already active.
    case sessionInactive
}

/// The display-mode method at address 2 did not give a usable result.
public enum DisplayModeTransitionError: Error, Equatable, Sendable {
    /// The device rejected the request with this error code.
    case rejected(code: String)
    /// The device did not answer within the deadline.
    case unanswered
    /// No device connected, maintenance in progress, or the method is not among those the device registered.
    case unavailable
    /// The device's reply is not what the display-mode method should return.
    case malformed

    /// Another device action is still executing.
    var isBusy: Bool {
        if case .rejected(let code) = self { return code == "busy" }
        return false
    }

    /// The device cannot enter the target mode right now: when the boot UI is not ready, the display gate blocks entry, or the decoding resources are not ready yet.
    /// The same request can succeed once the UI is ready (the Mac-side USB integration guide in the firmware repo's 11.23 refactor docs, "USB streaming display integration").
    var isDeviceNotReady: Bool {
        if case .rejected(let code) = self { return code == "unavailable" }
        return false
    }

    /// The request may already have taken effect, only the confirmation was not obtained: no answer, or the device replied `timeout` or `outcome_unknown`.
    var isUncertain: Bool {
        switch self {
        case .unanswered: true
        case .rejected(let code): code == "timeout" || code == "outcome_unknown"
        case .rejected, .unavailable, .malformed: false
        }
    }
}

/// Bring the device's display mode to the target and obtain confirmation.
/// Flow source: the Mac-side USB integration guide in the firmware repo's 11.23 refactor docs, "USB streaming display integration".
enum DisplayModeTransition {
    static let attemptLimit = 3
    static let busyBackoff: Duration = .milliseconds(200)
    /// The device-ready action (decoding resource preparation) is slower than a single busy; the backoff is widened.
    static let deviceNotReadyBackoff: Duration = .milliseconds(500)

    /// When the device replies `busy` or (on entering streaming) not ready, back off and retry with a new request number; the not-ready rejection of
    /// leaving the dashboard page stays strict, and an unconfirmed exit still does a clean re-entry. When the result is uncertain, read back the mode first: already
    /// the target counts as done, and a write must not be resent without confirmation.
    static func settle(
        _ target: USBDisplayMode,
        set: @Sendable (USBDisplayMode) async throws -> USBDisplayMode,
        read: @Sendable () async throws -> USBDisplayMode,
        pause: @Sendable (Duration) async throws -> Void
    ) async throws {
        for attempt in 1...attemptLimit {
            do {
                let mode = try await set(target)
                guard mode == target else { throw DisplayModeTransitionError.malformed }
                return
            } catch let error as DisplayModeTransitionError {
                if error.isUncertain, (try? await read()) == target { return }
                if attempt < attemptLimit {
                    if error.isBusy {
                        try await pause(busyBackoff)
                        continue
                    }
                    if error.isDeviceNotReady, target == .streaming {
                        try await pause(deviceNotReadyBackoff)
                        continue
                    }
                }
                throw error
            }
        }
    }
}

extension USBDisplayMode {
    /// Channel of the device display surface: while streaming it shows the frames of the plugin display session, otherwise the device's own dashboard page.
    var displayChannel: DisplayChannel {
        self == .streaming ? .plugin : .monitor
    }
}
