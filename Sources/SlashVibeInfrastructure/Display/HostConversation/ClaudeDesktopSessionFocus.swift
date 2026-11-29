import AppKit
import ApplicationServices
import Foundation
import SlashVibeDeviceProtocols

enum ClaudeDesktopSessionFocus {
    static func matchesSession(contextURL: URL, guiSessionID: String) -> Bool {
        let sessionID = guiSessionID.hasPrefix("local_") ? guiSessionID : "local_\(guiSessionID)"
        let isClaudeContext = contextURL.scheme == "https" && contextURL.host == "claude.ai"
            || contextURL.scheme == "app" && contextURL.host == "localhost"
        return isClaudeContext && contextURL.path == "/epitaxy/\(sessionID)"
    }

    static func acceptsComposer(role: String?, enabled: Bool?, valueSettable: Bool,
                                contextURL: URL, guiSessionID: String) -> Bool {
        role == kAXTextAreaRole && enabled != false && valueSettable
            && matchesSession(contextURL: contextURL, guiSessionID: guiSessionID)
    }

    static func waitUntilReady(guiSessionID: String) async -> Bool {
        guard !Task.isCancelled, AXIsProcessTrusted(), await activateClaude() else { return false }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !Task.isCancelled, ContinuousClock.now < deadline {
            let pid = await MainActor.run {
                let app = NSWorkspace.shared.frontmostApplication
                return app?.bundleIdentifier == "com.anthropic.claudefordesktop" ? app?.processIdentifier : nil
            }
            if let pid {
                let ready = await Task.detached {
                    focusComposer(pid: pid, guiSessionID: guiSessionID)
                }.value
                if ready, !Task.isCancelled {
                    return await MainActor.run {
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(400)) }
            catch { return false }
        }
        return false
    }

    @MainActor
    private static func activateClaude() async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        } catch {
            return false
        }
    }

    private static func focusComposer(pid: pid_t, guiSessionID: String) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        if let focused = element(app, kAXFocusedUIElementAttribute),
           let contextURL = containingWebAreaURL(focused),
           acceptsComposer(role: attribute(focused, kAXRoleAttribute) as? String,
                           enabled: attribute(focused, kAXEnabledAttribute) as? Bool,
                           valueSettable: valueIsSettable(focused), contextURL: contextURL,
                           guiSessionID: guiSessionID) {
            return true
        }
        guard let window = element(app, kAXFocusedWindowAttribute) else { return false }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        var stack = [(window, false)]
        var visited: [AXUIElement] = []
        var composers: [AXUIElement] = []
        while let (node, inSession) = stack.popLast() {
            guard ContinuousClock.now < deadline, visited.count < 600 else { return false }
            if visited.contains(where: { CFEqual($0, node) }) { continue }
            visited.append(node)
            if attribute(node, "AXHidden") as? Bool == true { continue }
            let role = attribute(node, kAXRoleAttribute) as? String
            var matches = inSession
            if role == "AXWebArea" {
                let rawURL = attribute(node, kAXURLAttribute)
                let url = (rawURL as? URL) ?? (rawURL as? String).flatMap(URL.init(string:))
                matches = url.map { matchesSession(contextURL: $0, guiSessionID: guiSessionID) } ?? false
                if !matches { continue }
            }
            if matches, role == kAXTextAreaRole,
               attribute(node, kAXEnabledAttribute) as? Bool != false, valueIsSettable(node) {
                composers.append(node)
            }
            if role == kAXStaticTextRole || role == kAXTextAreaRole || role == kAXTextFieldRole { continue }
            if let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                stack.append(contentsOf: children.map { ($0, matches) })
            }
        }
        // The input box is not guessed by position; a search box or multiple editors must not take over session input.
        guard composers.count == 1, let composer = composers.first else { return false }
        _ = AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard let focused = element(app, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(focused, composer)
    }

    private static func containingWebAreaURL(_ element: AXUIElement) -> URL? {
        var node = element
        for _ in 0..<32 {
            if attribute(node, kAXRoleAttribute) as? String == "AXWebArea" {
                let rawURL = attribute(node, kAXURLAttribute)
                return (rawURL as? URL) ?? (rawURL as? String).flatMap(URL.init(string:))
            }
            guard let parent = self.element(node, kAXParentAttribute) else { return nil }
            node = parent
        }
        return nil
    }

    private static func valueIsSettable(_ node: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(node, 0.1)
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private static func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(node, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(node, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
