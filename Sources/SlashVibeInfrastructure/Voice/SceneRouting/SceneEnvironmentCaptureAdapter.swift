import AppKit
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Scene environment capture adapter: frontmost app identity (Bundle ID + browser URL) and the AI-scene AX screen context.
///
/// This type is responsible only for MainActor input collection (frontmost app recognition, scene rules, key-down focus anchor),
/// and delegates all AX polling to the `AXCaptureActor` serial domain — AXUIElement is not Sendable,
/// and references can live only in a single isolation domain.
/// The URL is read only for browsers in the rule set `browserUrlReaders` (scene-routing.md "Scene determination"),
/// and the rules come through `SceneRulesSource` (remote + bundled fallback); AppleScript is forbidden (it triggers the
/// Automation TCC permission dialog, a separate permission surface from Accessibility).
/// AX screen-context capture is geometry-first (batch attribute reads including frame →
/// `VisualContextSelector` dual-path rendering, with no per-app branches); for the frozen-window OCR context see
/// `VisionHostScreenLineCaptureAdapter`.
@MainActor
public final class SceneEnvironmentCaptureAdapter: SceneEnvironmentSource {
    private let applicationTracker: FrontmostApplicationTracker
    private let rulesProvider: any SceneRulesSource
    private let focusedElementProvider: any CapturedFocusedElementSource
    private let captureActor = AXCaptureActor()

    public init(
        applicationTracker: FrontmostApplicationTracker,
        rulesProvider: any SceneRulesSource,
        focusedElementProvider: any CapturedFocusedElementSource
    ) {
        self.applicationTracker = applicationTracker
        self.rulesProvider = rulesProvider
        self.focusedElementProvider = focusedElementProvider
    }

    public func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return AppIdentity(bundleId: "")
        }
        let application = applicationTracker.application(processIdentifier: pid)
        let bundleId = application?.bundleIdentifier ?? ""
        let displayName = application?.localizedName
        guard !bundleId.isEmpty else { return AppIdentity(bundleId: "") }

        guard includeBrowserURL, AccessibilityPermissionManager.isTrusted() else {
            return AppIdentity(bundleId: bundleId, displayName: displayName)
        }
        let rules = await rulesProvider.currentRules()
        let lowercased = bundleId.lowercased()
        guard rules.browserUrlReaders.contains(where: { $0.lowercased() == lowercased }) else {
            return AppIdentity(bundleId: bundleId, displayName: displayName)
        }

        let url = await captureActor.readBrowserURL(pid: pid)
        return AppIdentity(bundleId: bundleId, url: url, displayName: displayName)
    }

    public func captureScreenContext() async -> HostScreenTextContext? {
        guard AccessibilityPermissionManager.isTrusted() else {
            SlashVibeLog.log("ax:capture_skipped reason=permission_denied", category: .voice)
            return nil
        }
        guard let pid = frontmostExternalProcessIdentifier() else {
            SlashVibeLog.log("ax:capture_skipped reason=no_target", category: .voice)
            return nil
        }
        let rules = await rulesProvider.currentRules()
        // The tail anchor (the key-down focus element) is collected first here: a MainActor stored-property read, with no AX IPC;
        // the single use domain of CapturedFocusedElement is AXCaptureActor (see that type's comment).
        let focus = await focusedElementProvider.capturedFocusedElement()
        return await captureActor.captureScreenContext(pid: pid, rules: rules, focus: focus)
    }

    // MARK: - Frontmost app

    private func frontmostExternalProcessIdentifier() -> pid_t? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return applicationTracker.lastExternalProcessIdentifier()
        }
        return frontmost.processIdentifier
    }
}
