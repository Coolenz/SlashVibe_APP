import AppKit
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
struct ClaudeConversationScrollTargetResolver {
    private let attribute: @MainActor (AXUIElement, String) -> CFTypeRef?
    private let frame: @MainActor (AXUIElement) -> CGRect?
    private let valueIsSettable: @MainActor (AXUIElement) -> Bool

    init(attribute: @escaping @MainActor (AXUIElement, String) -> CFTypeRef? = { Self.readAttribute($0, $1) },
         frame: @escaping @MainActor (AXUIElement) -> CGRect? = { ConversationScrollTargetResolver.frame($0) },
         valueIsSettable: @escaping @MainActor (AXUIElement) -> Bool = { node in
             var settable = DarwinBoolean(false)
             return AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable) == .success
                 && settable.boolValue
         }) {
        self.attribute = attribute
        self.frame = frame
        self.valueIsSettable = valueIsSettable
    }

    func resolve(guiSessionID: String) throws -> ConversationScrollTarget {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.anthropic.claudefordesktop" else { throw HostConversationScrollError.targetUnavailable }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = element(root, kAXFocusedWindowAttribute),
              let windowFrame = frame(window) else { throw HostConversationScrollError.targetUnavailable }
        let location = try locateBody(window: window, windowFrame: windowFrame, guiSessionID: guiSessionID)
        guard let hit = hit(root, point: location.point),
              belongsToBody(hit, window: window, guiSessionID: guiSessionID) else {
            throw HostConversationScrollError.targetUnavailable
        }
        return ConversationScrollTarget(pid: app.processIdentifier, window: window, windowFrame: windowFrame,
            relativePoint: CGPoint(x: location.point.x - windowFrame.minX, y: location.point.y - windowFrame.minY),
            context: location.context)
    }

    func locateBody(window: AXUIElement, windowFrame: CGRect,
                    guiSessionID: String) throws -> (point: CGPoint, context: AXUIElement?) {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
        var queue = [(window, false, Optional<CGRect>.none)]
        var visited: [AXUIElement] = []
        var composers: [CGRect] = []
        var areas: [CGRect] = []
        var context: AXUIElement?
        while let (node, inSession, parentBody) = queue.popLast() {
            guard ContinuousClock.now < deadline, visited.count < 1600 else { throw HostConversationScrollError.targetUnavailable }
            if visited.contains(where: { CFEqual($0, node) }) { continue }
            visited.append(node)
            if attribute(node, "AXHidden") as? Bool == true { continue }
            let role = attribute(node, kAXRoleAttribute) as? String
            var matches = inSession
            if role == "AXWebArea" {
                let raw = attribute(node, kAXURLAttribute)
                let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:))
                matches = url.map { Self.matches($0, guiSessionID: guiSessionID) } ?? false
                guard matches else { continue }
                if matches { context = node }
            }
            let classes = attribute(node, "AXDOMClassList") as? [String] ?? []
            let bounds = frame(node)
            var body = parentBody
            if matches, classes.contains("epitaxy-chat-panel-body"), let bounds {
                body = bounds.intersection(windowFrame)
            }
            if matches, let frame = bounds, windowFrame.intersects(frame) {
                if role == kAXTextAreaRole {
                    if valueIsSettable(node) { composers.append(frame) }
                } else if let body, classes.contains("overflow-y-auto"), frame.contains(body),
                          body.width >= 240, body.height >= 120 {
                    areas.append(body)
                    // The body scroll container is determined; history messages and the code editors in them do not take part in target calibration.
                    continue
                }
            }
            if [kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole, kAXButtonRole].contains(role ?? "") { continue }
            if let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children.map { ($0, matches, body) })
            }
        }
        guard let point = ClaudeConversationScrollCalibration.point(window: windowFrame, composers: composers, areas: areas) else {
            throw HostConversationScrollError.targetUnavailable
        }
        return (point, context)
    }

    func isCurrent(_ target: ConversationScrollTarget, guiSessionID: String) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              AXIsProcessTrusted(), let context = target.context,
              let window = element(AXUIElementCreateApplication(target.pid), kAXFocusedWindowAttribute),
              CFEqual(window, target.window) else { return false }
        let raw = attribute(context, kAXURLAttribute)
        guard let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:)) else { return false }
        guard Self.matches(url, guiSessionID: guiSessionID),
              let currentHit = hit(AXUIElementCreateApplication(target.pid), point: target.point) else { return false }
        return belongsToBody(currentHit, window: window, guiSessionID: guiSessionID)
    }

    static func matches(_ url: URL, guiSessionID: String) -> Bool {
        let id = guiSessionID.hasPrefix("local_") ? guiSessionID : "local_\(guiSessionID)"
        return ((url.scheme == "https" && url.host == "claude.ai") || (url.scheme == "app" && url.host == "localhost"))
            && url.path == "/epitaxy/\(id)"
    }

    private func belongsToBody(_ hit: AXUIElement, window: AXUIElement, guiSessionID: String) -> Bool {
        var node: AXUIElement? = hit
        var body = false
        var session = false
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(80))
        for _ in 0..<64 {
            guard ContinuousClock.now < deadline, let current = node else { return false }
            let role = attribute(current, kAXRoleAttribute) as? String
            if role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXButtonRole { return false }
            if (attribute(current, "AXDOMClassList") as? [String] ?? []).contains("epitaxy-chat-panel-body") { body = true }
            if role == "AXWebArea" {
                let raw = attribute(current, kAXURLAttribute)
                let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:))
                session = url.map { Self.matches($0, guiSessionID: guiSessionID) } ?? false
            }
            if CFEqual(current, window) { return body && session }
            node = element(current, kAXParentAttribute)
        }
        return false
    }

    private func hit(_ root: AXUIElement, point: CGPoint) -> AXUIElement? {
        var value: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &value) == .success else { return nil }
        return value
    }

    private static func readAttribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(node, 0.05)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success ? value : nil
    }

    private func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = attribute(node, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

enum ClaudeConversationScrollCalibration {
    static func point(window: CGRect, composers: [CGRect], areas: [CGRect]) -> CGPoint? {
        guard composers.count == 1, let composer = composers.first, window.contains(composer),
              composer.width >= 180, composer.minY > window.midY else { return nil }
        let candidates = areas.filter {
            $0.width >= composer.width * 0.8 && $0.height >= 120
                && $0.minX <= composer.midX && $0.maxX >= composer.midX
                && $0.minY < composer.minY - 120
                && !$0.intersects(composer)
        }
        guard candidates.count == 1, let area = candidates.first else { return nil }
        return CGPoint(x: composer.midX, y: area.midY)
    }
}
