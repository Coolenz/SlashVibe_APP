import Foundation

/// Scene environment capture boundary: foreground app identity (bundleId + browser URL) and AX screen text context.
/// Implemented by an Infrastructure adapter; any AX read failure returns an empty value/nil (best-effort, never throws).
/// Capture is geometry-first (batch attribute reads including frame → `VisualContextSelector`
/// dual-path rendering); a two-source consumption of "AX main context + OCR supplement".
public protocol SceneEnvironmentSource: Sendable {
    /// Foreground app identity; empty string when bundleId is unknown. When includeBrowserURL is false only the
    /// software identity is returned (the production adapter skips the browser URL AX read); native software identity capture does not require AX authorization.
    /// Tried only for browsers (rule set browserUrlReaders) when reading the URL.
    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity
    /// AX screen text context (`HostScreenTextContext`: ordered lines + line-level rectangles). Returns nil when accessibility is not authorized /
    /// there is no foreground external app / capture failed / there is no content, and the implementation logs diagnostics (including tier attribution).
    func captureScreenContext() async -> HostScreenTextContext?
}
