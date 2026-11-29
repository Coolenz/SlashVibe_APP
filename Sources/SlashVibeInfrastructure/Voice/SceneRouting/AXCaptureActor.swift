import ApplicationServices
import Foundation
import SlashVibeDomain

/// AX capture serial domain: owns all `AXUIElement` references; creation and children / attribute reads all run here,
/// takes only pid / rules from outside and emits only Sendable plain values; the actor does not touch AppKit.
/// AXAPI polling reads do not require the main thread — the serial actor provides the guarantee "AXUIElement is not Sendable →
/// single isolation domain" and does not block the main thread.
/// AX screen-context capture is geometry-first (batch attribute reads including frame →
/// `VisualContextSelector` dual-path rendering).
actor AXCaptureActor {
    /// URL read budget (placeholder values, to be tuned later from measurements).
    private static let urlReadDeadline: TimeInterval = 0.15
    /// Timeout of a single AX IPC (seconds). Unset, it defaults to 6s, and an unresponsive app would hang a single call that has no deadline interception.
    private static let axMessagingTimeout: TimeInterval = 0.25
    /// Node cap for the AX tree traversal of URL reads (prevents large pages from slowing capture).
    private static let maxVisitedNodes = 400
    /// AI-scene node / time budget: the conversation area is late in document order (the sidebar comes first), so the sidebar must be walked before reaching the body,
    /// and the budget is significantly larger than a shallow traversal. The Electron settled tree measures ~535 nodes, leaving headroom up to 800.
    private static let aiNodeBudget = 800
    private static let aiDeadline: TimeInterval = 0.3

    /// Reads only the browser window and toolbar, and does not enter the web page body.
    func readBrowserURL(pid: pid_t) -> String? {
        guard AccessibilityPermissionManager.isTrusted() else { return nil }
        let appElement = makeApplicationElement(pid: pid)
        guard let window = focusedWindow(of: appElement) else { return nil }
        let deadline = Date().addingTimeInterval(Self.urlReadDeadline)

        return AXBrowserURLReader.find(
            in: window,
            nodeBudget: Self.maxVisitedNodes,
            withinBudget: { Date() <= deadline },
            readNode: { element in
                let role = self.stringAttribute(kAXRoleAttribute as CFString, from: element) ?? ""
                let document = (role == "AXWindow" || role == "AXWebArea")
                    ? (self.urlAttribute(kAXDocumentAttribute as CFString, from: element)
                        ?? self.urlAttribute("AXURL" as CFString, from: element)) : nil
                guard role == "AXTextField" else {
                    return AXBrowserURLNode(role: role, document: document)
                }
                return AXBrowserURLNode(
                    role: role,
                    document: document,
                    subrole: self.stringAttribute(kAXSubroleAttribute as CFString, from: element),
                    description: self.stringAttribute("AXDescription" as CFString, from: element),
                    value: self.stringAttribute(kAXValueAttribute as CFString, from: element)
                )
            },
            readChildren: { self.children(of: $0) ?? [] }
        )
    }

    // MARK: - AX screen context (geometry edition: batch attribute reads → Domain selector)

    /// Screen-text context capture (scene-routing.md "AX screen context"): a batch-attribute DFS produces
    /// `[HostScreenTextFragment]` + a geometric `ComposerAnchor`, and calls `VisualContextSelector.render`.
    /// Each node gets one `AXUIElementCopyMultipleAttributeValues` batch read (including frame) + one
    /// children read (three-state semantics preserved for diagnostics). The rule source of truth is in Domain; only mechanical conversion is done here.
    /// `focus` is the focused element captured at key-down (used for composer identity determination). Returns
    /// nil on failure / no content (best-effort, does not block the main dictation path).
    func captureScreenContext(
        pid: pid_t,
        rules: SceneRules,
        focus: CapturedFocusedElement?
    ) -> HostScreenTextContext? {
        let startedAt = ContinuousClock.now
        var windowStatus = AXError.success
        let appElement = makeApplicationElement(pid: pid)
        guard let window = focusedWindow(of: appElement, onFailure: { windowStatus = $0 }) else {
            SlashVibeLog.log("ax:capture_done pid=\(pid) reason=window_unavailable axStatus=\(windowStatus.rawValue) elapsedMs=\(Self.elapsedMs(since: startedAt))", category: .voice)
            return nil
        }
        let windowRect = readCandidateAttributes(from: window).frame

        let focusElement = focus?.element
        var childrenStatus: AXError?
        var diagnostics = AXCaptureDiagnostics()
        let collector = AXTextFragmentCollector<AXUIElement>(
            nodeBudget: Self.aiNodeBudget,
            deadline: Date().addingTimeInterval(Self.aiDeadline),
            readChildren: { [weak self] in
                self?.children(
                    of: $0,
                    onFailure: { childrenStatus = $0 },
                    onRead: { diagnostics.recordChildren(status: $0, count: $1) }
                )
            },
            readAttributes: { [weak self] in
                let attributes = self?.readCandidateAttributes(from: $0)
                    ?? AXCandidateNodeAttributes(role: nil, subrole: nil, value: nil, title: nil, description: nil, placeholder: nil, frame: nil)
                diagnostics.record(attributes)
                return attributes
            },
            isComposerNode: { node in
                guard let focusElement else { return false }
                return CFEqual(node, focusElement)
            }
        )
        collector.walk(window)
        let fragments = collector.fragments
        let tier = VisualContextSelector.usesGeometry(
            fragments: fragments, composerAnchor: collector.composerAnchor, windowRect: windowRect
        ) ? 1 : 2
        let rendered = VisualContextSelector().render(
            fragments: fragments,
            recipe: rules.aiContextRecipe,
            composerAnchor: collector.composerAnchor,
            windowRect: windowRect
        )
        let reason = collector.stopReason ?? (rendered != nil ? "ok" : (fragments.isEmpty ? "no_candidates" : "filtered_empty"))
        let failureStatus = childrenStatus.map { " axStatus=\($0.rawValue)" } ?? ""
        // Only an empty result extends the existing summary line; no per-node logging, and no raw attribute text is recorded.
        let emptyDetails = rendered == nil ? " \(diagnostics.summary)" : ""
        SlashVibeLog.log(
            "ax:capture_done pid=\(pid) reason=\(reason) tier=\(tier)\(failureStatus) nodes=\(collector.visitedNodes) fragments=\(fragments.count) composer=\(collector.composerAnchor != nil) lines=\(rendered?.lines.count ?? 0) elapsedMs=\(Self.elapsedMs(since: startedAt))\(emptyDetails)",
            category: .voice
        )
        return rendered
    }

    /// One batch read per node fetches all attributes the collector needs (role/subrole/value/title/description/
    /// placeholder + geometry). frame prefers `AXFrame`, and when missing is synthesized from `AXPosition` + `AXSize`.
    /// A missing/unsupported single attribute is kCFNull in the batch result, normalized to nil.
    private nonisolated func readCandidateAttributes(from element: AXUIElement) -> AXCandidateNodeAttributes {
        let names: [String] = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute,
            "AXDescription", "AXPlaceholderValue",
            "AXFrame", kAXPositionAttribute, kAXSizeAttribute,
        ]
        var results: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &results) == .success,
              let values = results as? [AnyObject], values.count == names.count else {
            return AXCandidateNodeAttributes(
                role: nil, subrole: nil, value: nil, title: nil,
                description: nil, placeholder: nil, frame: nil
            )
        }
        func string(_ index: Int) -> String? { values[index] as? String }
        return AXCandidateNodeAttributes(
            role: string(0),
            subrole: string(1),
            value: string(2),
            title: string(3),
            description: string(4),
            placeholder: string(5),
            frame: Self.screenRect(frame: values[6], position: values[7], size: values[8])
        )
    }

    /// Geometry normalization: AXFrame (AXValue AXCGRect) preferred, otherwise synthesized from AXPosition + AXSize.
    private nonisolated static func screenRect(frame: AnyObject?, position: AnyObject?, size: AnyObject?) -> HostScreenRect? {
        if let rect = cgValue(CGRect.zero, frame, .cgRect) {
            return HostScreenRect(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
        }
        guard let point = cgValue(CGPoint.zero, position, .cgPoint),
              let dimensions = cgValue(CGSize.zero, size, .cgSize) else { return nil }
        return HostScreenRect(x: point.x, y: point.y, width: dimensions.width, height: dimensions.height)
    }

    /// Take the value after discriminating the CF value by typeID: a missing attribute in the batch result is kCFNull and cannot be used as an AXValue.
    private nonisolated static func cgValue<T>(_ storage: T, _ value: AnyObject?, _ type: AXValueType) -> T? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        var copy = storage
        return AXValueGetValue(axValue, type, &copy) ? copy : nil
    }

    // MARK: - AX basics
    //
    // This group of primitives are pure C calls (they do not touch the actor's mutable state), marked nonisolated so that traversal closures
    // formed within the actor domain can call them synchronously; private visibility + isolated entry methods guarantee they are reached only from this actor's
    // synchronous call chain — at runtime all of it runs on the serial executor, and AXUIElement references do not leave the domain.

    /// The traversal's deadline check happens only between nodes, so a single IPC must cap itself, otherwise the budget cannot stop a hang.
    private nonisolated func makeApplicationElement(pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(element, Float(Self.axMessagingTimeout))
        return element
    }

    /// The messaging timeout is a per-element reference attribute: the 0.25s set on the application element
    /// is not inherited by new references obtained during traversal (focusedWindow / children return values),
    /// and without extra setting an unresponsive app takes the system default 6s on every IPC. A local call (no IPC), applied uniformly.
    private nonisolated func applyingMessagingTimeout(_ element: AXUIElement) -> AXUIElement {
        _ = AXUIElementSetMessagingTimeout(element, Float(Self.axMessagingTimeout))
        return element
    }

    private nonisolated static func elapsedMs(since start: ContinuousClock.Instant) -> Int64 {
        let duration = start.duration(to: .now).components
        return duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000
    }

    private nonisolated func focusedWindow(
        of appElement: AXUIElement,
        onFailure: (AXError) -> Void = { _ in }
    ) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value)
        guard status == .success, let value else {
            onFailure(status)
            return nil
        }
        // The AX attribute contract guarantees kAXFocusedWindow returns a UI element (same pattern as FocusedTextTranscriptPublisher)
        return applyingMessagingTimeout(value as! AXUIElement)
    }

    private nonisolated func urlAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        if let url = value as? URL { return url.absoluteString }
        return value as? String
    }

    private nonisolated func stringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    /// A leaf node may not support AXChildren or have a value; both cases are treated as no child nodes.
    /// A real IPC error still returns nil and must not be disguised as a fully traversed result.
    private nonisolated func children(
        of element: AXUIElement,
        onFailure: (AXError) -> Void = { _ in },
        onRead: (AXError, Int?) -> Void = { _, _ in }
    ) -> [AXUIElement]? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        let decoded = Self.decodeChildren(status: status, value: value)
        onRead(status, decoded?.count)
        guard let array = decoded else {
            onFailure(status)
            return nil
        }
        return array.map { applyingMessagingTimeout($0) }
    }

    /// Normalize an AX return value into the traverser's three states: has children / leaf / read failed.
    nonisolated static func decodeChildren(status: AXError, value: CFTypeRef?) -> [AXUIElement]? {
        switch status {
        case .attributeUnsupported, .noValue:
            return []
        case .success:
            return value as? [AXUIElement]
        default:
            return nil
        }
    }

}
