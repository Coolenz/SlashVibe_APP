import AppKit
import SlashVibeDeviceProtocols
import SwiftUI
import SlashVibeApplication

/// A real first responder inside the isolated tutorial. The normal global Return
/// route must reach this control; a hardware notification alone never submits.
struct OnboardingPracticeInput: NSViewRepresentable {
    @ObservedObject var tutorial: DeviceTutorialCoordinator
    var editable: Bool
    var text: String
    var requestFocus: Bool
    var usesLightSurface = false

    private var interfaceFont: NSFont {
        let name = AppLocale.resolvedIdentifier == "zh-Hans" ? "NotoSansSC-Thin_Regular" : "SpaceGrotesk-Light"
        guard let font = NSFont(name: name, size: max(12, Theme.Layout.night(18 * 0.75))) else {
            preconditionFailure("Missing onboarding editor font: \(name)")
        }
        return font
    }

    func makeNSView(context: Context) -> NSScrollView {
        let view = PracticeTextView()
        view.drawsBackground = false
        view.textColor = usesLightSurface ? NSColor(Color(hex: 0x202123)) : NSColor(Theme.Colors.textPrimary)
        BundledInterfaceFonts.register()
        view.font = interfaceFont
        view.isRichText = false
        view.textContainerInset = NSSize(width: 12, height: 10)
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        view.coordinator = tutorial
        tutorial.practiceTargetIsFocused = { [weak view] in view?.isPracticeFocused == true }
        tutorial.focusPractice = { [weak view] in
            guard let view, let window = view.window else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            view.coordinator?.practiceFocused()
        }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? PracticeTextView else {
            preconditionFailure("Missing practice editor")
        }
        view.font = interfaceFont
        view.textColor = usesLightSurface ? NSColor(Color(hex: 0x202123)) : NSColor(Theme.Colors.textPrimary)
        view.insertionPointColor = usesLightSurface ? .black : .white
        view.isEditable = editable
        view.isSelectable = true
        if view.string != text { view.string = text }
        let expected = text
        let step = tutorial.snapshot.step
        DispatchQueue.main.async { [weak view, weak tutorial] in
            guard let view, let tutorial, tutorial.snapshot.step == step else { return }
            if let scroll = view.enclosingScrollView, let container = view.textContainer,
               let layout = view.layoutManager {
                view.setFrameSize(NSSize(width: scroll.contentSize.width, height: max(1, view.frame.height)))
                layout.ensureLayout(for: container)
                view.setFrameSize(NSSize(width: scroll.contentSize.width,
                    height: max(scroll.contentSize.height, layout.usedRect(for: container).height + 20)))
            }
            if requestFocus && !view.didRequestFocus && view.window != nil {
                view.didRequestFocus = true
                if step == .openConversation {
                    tutorial.focusPractice?()
                } else {
                    view.window?.makeFirstResponder(view)
                }
            }
            if view.isPracticeFocused {
                tutorial.practiceFocused()
                if editable && view.string == expected { tutorial.presentedDraft(expected) }
            }
        }
    }

    final class PracticeTextView: NSTextView {
        weak var coordinator: DeviceTutorialCoordinator?
        var didRequestFocus = false
        var isPracticeFocused: Bool { NSApp.isActive && window?.isKeyWindow == true && window?.firstResponder === self }
        override var acceptsFirstResponder: Bool { true }
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { Task { @MainActor [weak self] in self?.coordinator?.practiceFocused() } }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            coordinator?.practiceFocusLost()
            return super.resignFirstResponder()
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76 {
                coordinator?.receivePracticeReturn()
            } else { super.keyDown(with: event) }
        }
        override func didChangeText() {
            super.didChangeText()
            coordinator?.editDraft(string)
        }
    }
}
