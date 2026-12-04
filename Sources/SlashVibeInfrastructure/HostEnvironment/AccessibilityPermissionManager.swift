import AppKit
@preconcurrency import ApplicationServices
import Foundation

public enum AccessibilityPermissionManager {
    private static let promptRequestedDefaultsKey = InfrastructureStorageKeys.Accessibility.promptRequested
    private static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    public static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt, !AXIsProcessTrusted(), shouldPromptForTrust() {
            let options = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
            ] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }

        return AXIsProcessTrusted()
    }

    public static func requestTrustIfNeeded() -> Bool {
        isTrusted(prompt: true)
    }

    /// Re-prompts for Accessibility when text delivery needs synthetic input or AX APIs.
    public static func requestTrustForTextDelivery() -> Bool {
        guard AppBundleIdentity.isPackagedApp else {
            return false
        }

        if isTrusted() {
            return true
        }

        let options = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    public static func openSystemSettings() {
        NSWorkspace.shared.open(settingsURL)
    }

    /// Electron/Chromium lazy activation: set AXEnhancedUserInterface=true on the target app,
    /// forcing the rendering layer's AX tree to activate (measured: after about 3s the focused element / input text / AX content become readable).
    /// It is not restored after being set; a return of -25208 (NotImplemented) also means it took effect internally, so callers must not treat it as a failure.
    @MainActor
    public static func setEnhancedUserInterface(processIdentifier: pid_t) -> AXError {
        let applicationElement = AXUIElementCreateApplication(processIdentifier)
        return AXUIElementSetAttributeValue(
            applicationElement,
            "AXEnhancedUserInterface" as CFString,
            kCFBooleanTrue
        )
    }

    private static func shouldPromptForTrust(
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard !defaults.bool(forKey: promptRequestedDefaultsKey) else {
            return false
        }
        defaults.set(true, forKey: promptRequestedDefaultsKey)
        return true
    }
}
