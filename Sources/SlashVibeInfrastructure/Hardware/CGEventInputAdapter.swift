import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Default Return / Undo CGEvent handlers and the Agent stop-shortcut adapter.
/// Injected into Application by `SpeechComposition` / `AgentComposition`;
/// the Application layer itself does not depend on CoreGraphics — OS adapter behavior lives in this layer.
public enum CGEventInputAdapter {
    @MainActor
    public static func stopFocusedAgentTask() async {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundleIdentifier = app.bundleIdentifier,
              bundleIdentifier == "com.openai.codex" || bundleIdentifier == "com.anthropic.claudefordesktop" else { return }
        let pid = app.processIdentifier
        let presses = await Task.detached {
            focusedStopPressCount(pid: pid, bundleIdentifier: bundleIdentifier)
        }.value
        guard let presses, !Task.isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            SlashVibeLog.log("Agent stop skipped: focus a supported Code conversation input", category: .display, level: .warning)
            return
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: false) else {
            SlashVibeLog.log("Agent stop failed: cannot create Escape events", category: .display, level: .error)
            return
        }
        down.flags = []
        up.flags = []
        for index in 0..<presses {
            if index > 0 {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
            }
            guard !Task.isCancelled,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            down.postToPid(pid)
            up.postToPid(pid)
        }
        SlashVibeLog.log("Agent stop shortcut dispatched to \(bundleIdentifier)", category: .display, level: .info)
    }

    private static func focusedStopPressCount(pid: pid_t, bundleIdentifier: String) -> Int? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.1)
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            AXUIElementSetMessagingTimeout(element, 0.1)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }
        guard let focused = attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        var element = focused as! AXUIElement
        let role = attribute(element, kAXRoleAttribute) as? String
        let isTextInput = role == kAXTextAreaRole || role == kAXTextFieldRole
        guard isTextInput else { return nil }
        if bundleIdentifier == "com.openai.codex" { return 2 }
        for _ in 0..<24 {
            if attribute(element, kAXRoleAttribute) as? String == "AXWebArea" {
                let urlValue = attribute(element, kAXURLAttribute)
                let url = (urlValue as? URL)?.absoluteString ?? (urlValue as? String)
                let title = attribute(element, kAXTitleAttribute) as? String
                if let count = FocusedAgentTaskStopPolicy.escapePressCount(
                    bundleIdentifier: bundleIdentifier, isTextInput: isTextInput,
                    contextURL: url, contextTitle: title
                ) { return count }
            }
            guard let parent = attribute(element, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return nil
    }

    public static let returnKey: @Sendable () -> Void = {
        guard let source = CGEventSource(stateID: .combinedSessionState)
            ?? CGEventSource(stateID: .hidSystemState)
        else {
            return
        }
        let returnKeyCode: CGKeyCode = 36
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: returnKeyCode, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: returnKeyCode, keyDown: false)
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    public static let undoTextInput: @Sendable () -> Void = {
        guard let source = CGEventSource(stateID: .combinedSessionState)
            ?? CGEventSource(stateID: .hidSystemState)
        else {
            return
        }
        let zKeyCode: CGKeyCode = 6
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: zKeyCode, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: zKeyCode, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}
