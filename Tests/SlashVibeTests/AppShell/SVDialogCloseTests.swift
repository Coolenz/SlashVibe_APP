import AppKit
import SlashVibeDeviceProtocols
import SwiftUI
import Testing
@testable import SlashVibeApp

/// Dispatches a synthetic Esc event via `NSApp.sendEvent` in a hidden ordinary window, covering the real event dispatch path.
@Suite(.serialized)
@MainActor
struct SVDialogCloseTests {
    private static let canvas = CGSize(width: 800, height: 600)

    @Test
    func escapeClosesModalWithoutFocusedControl() async throws {
        var closeCount = 0
        let window = makeWindow(SVDialog(title: "Title", width: .points(560), height: 220, onClose: { closeCount += 1 }) { Text("Body") })
        defer { window.orderOut(nil) }
        try await settle()
        window.makeFirstResponder(nil)

        NSApp.sendEvent(try keyEvent(window: window))
        #expect(closeCount == 1)
    }

    @Test
    func escapeReachesOnlyTopmostModal() async throws {
        var lowerCount = 0
        var upperCount = 0
        let state = StackState()
        let window = makeWindow(StackedModals(state: state, onLower: { lowerCount += 1 }, onUpper: { upperCount += 1 }))
        defer { window.orderOut(nil) }
        try await settle()
        state.showsUpper = true
        try await settle()

        NSApp.sendEvent(try keyEvent(window: window))
        #expect(upperCount == 1)
        #expect(lowerCount == 0)

        state.showsUpper = false
        try await settle()
        NSApp.sendEvent(try keyEvent(window: window))
        #expect(lowerCount == 1)
    }

    @Test
    func escapeWithoutCloseActionIsConsumedAndDoesNotReachLowerModal() async throws {
        var lowerCount = 0
        let state = StackState()
        state.upperClosable = false
        let window = makeWindow(StackedModals(state: state, onLower: { lowerCount += 1 }, onUpper: {}))
        defer { window.orderOut(nil) }
        try await settle()
        state.showsUpper = true
        try await settle()

        let event = try keyEvent(window: window)
        #expect(SVModalEscapeRouter.shared.consumes(event))
        #expect(lowerCount == 0)
    }

    @Test
    func escapeDuringInputMethodCompositionStaysWithTextInput() async throws {
        var closeCount = 0
        let window = makeWindow(SVDialog(title: "Title", width: .points(560), height: 220, onClose: { closeCount += 1 }) { Text("Body") })
        defer { window.orderOut(nil) }
        try await settle()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        window.contentView?.addSubview(textView)
        #expect(window.makeFirstResponder(textView))
        textView.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.hasMarkedText())

        let event = try keyEvent(window: window)
        #expect(!SVModalEscapeRouter.shared.consumes(event))
        #expect(closeCount == 0)
    }

    // MARK: - Helpers

    private func makeWindow(_ view: some View) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.canvas),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view
            .frame(width: Self.canvas.width, height: Self.canvas.height)
            .appLockedAppearance())
        window.orderFrontRegardless()
        return window
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(120))
    }

    private func keyEvent(window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: SVModalEscapeRouter.escapeKeyCode))
    }
}

@MainActor
final class StackState: ObservableObject {
    @Published var showsUpper = false
    @Published var upperClosable = true
}

struct StackedModals: View {
    @ObservedObject var state: StackState
    let onLower: () -> Void
    let onUpper: () -> Void

    var body: some View {
        ZStack {
            SVDialog(title: "Lower", width: .points(560), height: 260, onClose: onLower) {
                Text("Lower")
            }
            if state.showsUpper {
                SVDialog(title: "Upper", width: .points(560), height: 196,
                    onClose: state.upperClosable ? onUpper : nil) { Text("Upper") }
            }
        }
    }
}
