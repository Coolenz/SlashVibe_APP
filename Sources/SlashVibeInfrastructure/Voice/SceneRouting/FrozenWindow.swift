import AppKit
import CoreGraphics
import Foundation

/// The target window frozen at key-down (the product of exact binding).
/// `windowID` is the window server's immutable identifier, from the same source as `SCWindow.windowID` —
/// visual capture uses it to locate the unique SCWindow and captures only that one window.
public struct FrozenWindow: Sendable, Equatable {
    public let windowID: CGWindowID
    /// AX window frame (global screen coordinates, points).
    public let frame: CGRect
    public let owningPID: pid_t
    public let title: String?
    /// The time point of freezing (anchor capture).
    public let frozenAt: Date

    public init(windowID: CGWindowID, frame: CGRect, owningPID: pid_t, title: String?, frozenAt: Date) {
        self.windowID = windowID
        self.frame = frame
        self.owningPID = owningPID
        self.title = title
        self.frozenAt = frozenAt
    }
}

/// Provider of the key-down frozen window. The publisher completes the binding at the same linearization point
/// as anchor capture (`captureCurrentTarget`); the visual capture adapter obtains it through this protocol and does not resolve windows itself.
public protocol FrozenWindowSource: Sendable {
    @MainActor func frozenWindow() async -> FrozenWindow?
}

/// Exact binding from the AX focused window → CGWindowID (scene-routing.md "Window freezing and OCR").
///
/// A single path with no pid+z-order guessing fallback; if any step fails it returns nil:
/// the caller logs a failure reason and explicitly determines that this session has no visual context.
/// 1. Primary path: the AX window frame (`AXPosition` + `AXSize`) is exactly aligned with the `kCGWindowBounds` of the same-pid entry from `CGWindowListCopyWindowInfo`
///    (both sides come from the same window server, in the same screen space);
/// 2. Alternative exact path: hit-test the AX window's center point with `NSWindow.windowNumber(at:)` to directly get the
///    topmost window number (public API, still anchored to the AX focused window, not a guess).
@MainActor
enum FocusedWindowBinder {
    /// Frame alignment tolerance (points): rounding differences between the AX and CG sides.
    private static let frameTolerance: CGFloat = 2

    static func bind(windowElement: AXUIElement?, processIdentifier: pid_t) -> FrozenWindow? {
        guard let windowElement else { return nil }
        let frozenAt = Date()
        guard let frame = axFrame(of: windowElement) else { return nil }
        let windowInfos = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        let candidates: [(windowID: CGWindowID, bounds: CGRect, title: String?)] = windowInfos.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? Int32) == processIdentifier,
                  let windowID = info[kCGWindowNumber as String] as? Int else { return nil }
            let bounds = CGRect(dictionaryRepresentation: info[kCGWindowBounds as String] as? NSDictionary ?? [:]) ?? .zero
            let title = info[kCGWindowName as String] as? String
            return (CGWindowID(windowID), bounds, title)
        }
        guard !candidates.isEmpty else { return nil }

        // 1. Exact frame alignment
        if let match = candidates.first(where: { framesMatch($0.bounds, frame) }) {
            return FrozenWindow(windowID: match.windowID, frame: frame, owningPID: processIdentifier, title: match.title, frozenAt: frozenAt)
        }

        // 2. Center-point hit-test (public API: returns the topmost window number at that point)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let hitNumber = NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0)
        if hitNumber != 0, let match = candidates.first(where: { $0.windowID == CGWindowID(hitNumber) }) {
            return FrozenWindow(windowID: match.windowID, frame: frame, owningPID: processIdentifier, title: match.title, frozenAt: frozenAt)
        }
        return nil
    }

    private static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= frameTolerance
            && abs(lhs.origin.y - rhs.origin.y) <= frameTolerance
            && abs(lhs.width - rhs.width) <= frameTolerance
            && abs(lhs.height - rhs.height) <= frameTolerance
    }

    private static func axFrame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              let positionValue else { return nil }
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let sizeValue else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }
}
