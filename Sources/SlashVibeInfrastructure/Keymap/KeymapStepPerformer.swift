import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// The execution side of "step strings" in the mapping file: simulate shortcuts, type text, open apps or URLs.
/// Simulating keys needs Accessibility permission; without it this step is skipped and logged, with no dialog.
public enum KeymapStepPerformer {
    public enum Outcome: Equatable, Sendable {
        case done
        case needsAccessibility
        case failed(String)
    }

    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    @MainActor
    public static func pressShortcut(keyCode: UInt16, modifiers: Modifiers) -> Outcome {
        guard AXIsProcessTrusted() else { return .needsAccessibility }
        guard let source = CGEventSource(stateID: .combinedSessionState) ?? CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .failed("cannot create key events")
        }
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return .done
    }

    /// Send Unicode characters in segments, not through the clipboard and without changing the user's clipboard content.
    @MainActor
    public static func typeText(_ text: String) -> Outcome {
        guard AXIsProcessTrusted() else { return .needsAccessibility }
        guard let source = CGEventSource(stateID: .combinedSessionState) ?? CGEventSource(stateID: .hidSystemState) else {
            return .failed("cannot create event source")
        }
        let units = Array(text.utf16)
        var index = 0
        // A single CGEventKeyboardSetUnicodeString event carries at most 20 UTF-16 units.
        while index < units.count {
            var end = min(index + 20, units.count)
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            var chunk = Array(units[index..<end])
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return .failed("cannot create key events")
            }
            down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            index = end
        }
        return .done
    }

    /// `app` can be a bundle id or an app name (looks for `<name>.app` in the system and the user's "Applications" directories).
    @MainActor
    public static func openApp(_ app: String) async -> Outcome {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: app) ?? applicationNamed(app) else {
            return .failed("app not found: \(app)")
        }
        do {
            _ = try await workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return .done
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func applicationNamed(_ name: String) -> URL? {
        let fileManager = FileManager.default
        let folders = [FileManager.SearchPathDomainMask.localDomainMask, .userDomainMask, .systemDomainMask]
            .flatMap { fileManager.urls(for: .applicationDirectory, in: $0) }
        let bundleName = name.hasSuffix(".app") ? name : name + ".app"
        return folders.map { $0.appendingPathComponent(bundleName) }.first { fileManager.fileExists(atPath: $0.path) }
    }

    @MainActor
    public static func openURL(_ url: URL) -> Outcome {
        NSWorkspace.shared.open(url) ? .done : .failed("cannot open \(url.absoluteString)")
    }

    @MainActor
    public static func frontmostBundleIdentifier() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }
}
