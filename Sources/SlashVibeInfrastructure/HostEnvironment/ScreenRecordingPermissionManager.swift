import CoreGraphics
import Foundation

/// Screen Recording authorization surface (TCC).
///
/// Authorization does **not take effect hot** for an already-running process: after `CGRequestScreenCaptureAccess` succeeds,
/// the current process's ScreenCaptureKit / window screenshots still get empty frames, and the app must be restarted
/// (for the constraints table see docs/modules/SlashVibeApp/permissions.md).
public enum ScreenRecordingPermissionManager {
    /// Whether the current process has been granted Screen Recording. Returns true immediately after the authorization action,
    /// but the old process still needs a restart to capture real frames — restart guidance is handled by the settings page, and this API does not distinguish.
    public static func preflight() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Request authorization (system dialog). Returns whether authorized: false when the user denies / has denied before.
    /// When already authorized, it returns true directly with no dialog.
    @discardableResult
    public static func request() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static let probeArgument = "--slashvibe-screen-permission-probe"

    public enum ProbeError: Error {
        case unexpectedExit(Int32)
    }

    /// Checks TCC through a read-only child process of the same signed executable, bypassing the old process's permission cache.
    /// The child process exits before App initialization, and does not take screenshots, request authorization, or start business logic or windows.
    public static func freshPreflight(executableURL: URL) async throws -> Bool {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = [probeArgument]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            process.waitUntilExit()
            timeout.cancel()
            switch process.terminationStatus {
            case 0: return true
            case 1: return false
            default: throw ProbeError.unexpectedExit(process.terminationStatus)
            }
        }.value
    }
}
