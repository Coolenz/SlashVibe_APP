import ApplicationServices
import Foundation
import SlashVibeDomain

/// The focused AX element reference captured at key-down: an explicit carrier passed one way across isolation domains.
/// `AXUIElement` is not Sendable; the legitimacy of this `@unchecked Sendable` wrapper comes from the single-use-domain contract —
/// after leaving the capture domain (MainActor) it enters only `AXCaptureActor` (the serial actor exclusively owns all AX references),
/// and is not used in a third isolation domain (precedent: `CapturedFocusTarget` follows the same pattern).
public struct CapturedFocusedElement: @unchecked Sendable {
    let element: AXUIElement

    public init(element: AXUIElement) {
        self.element = element
    }
}

/// Exposes to nearby-text collection the focused AX element already captured at key-down (the tail collection anchor).
/// The element's lifetime is aligned with the dictation session (captured at key down, cleared at teardown);
/// with no valid capture (Electron AX not activated / session ended) it returns nil, and the caller degrades to head-only collection.
/// Accessed only under MainActor isolation: capture-side storage and reads are both on the main thread; leaving the main thread requires wrapping in
/// `CapturedFocusedElement` and handing it to AXCaptureActor.
public protocol CapturedFocusedElementSource {
    @MainActor func capturedFocusedElement() async -> CapturedFocusedElement?
    @MainActor func capturedSourceApplication() async -> CapturedSourceApplication?
}

/// The software and window frozen at the same point as the text-write target; the AX window is passed only to AXCaptureActor.
public struct CapturedSourceApplication: @unchecked Sendable {
    let processIdentifier: pid_t
    let identity: AppIdentity
    let window: AXUIElement?
}

public extension CapturedFocusedElementSource {
    @MainActor func capturedSourceApplication() async -> CapturedSourceApplication? { nil }
}
