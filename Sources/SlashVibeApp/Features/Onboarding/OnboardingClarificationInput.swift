import AppKit
import SlashVibeDeviceProtocols
import SwiftUI
import SlashVibeApplication

/// Invisible native responder for hardware confirmation. Options stay on the device.
/// The existing hardware Return route must still reach this control.
struct OnboardingClarificationInput: NSViewRepresentable {
    @ObservedObject var tutorial: DeviceTutorialCoordinator

    func makeNSView(context: Context) -> ChoiceView {
        let view = ChoiceView()
        view.tutorial = tutorial
        view.setAccessibilityElement(false)
        view.setAccessibilityChildren([])
        tutorial.practiceTargetIsFocused = { [weak view] in view?.isPracticeFocused == true }
        tutorial.focusPractice = { [weak view] in
            guard let view, let window = view.window else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ view: ChoiceView, context: Context) {
        view.options = tutorial.clarificationOptions.map { ($0.id, $0.label) }
        view.selected = tutorial.snapshot.clarificationSelectionMade == true ? tutorial.snapshot.selectedOptionID : nil
        DispatchQueue.main.async { [weak view] in
            guard let view, !view.requestedFocus, let window = view.window,
                  NSApp.isActive, window.isKeyWindow else { return }
            view.requestedFocus = window.makeFirstResponder(view)
        }
    }

    final class ChoiceView: NSView {
        weak var tutorial: DeviceTutorialCoordinator?
        var options: [(UInt64, String)] = []
        var selected: UInt64?
        var requestedFocus = false
        override var acceptsFirstResponder: Bool { true }
        var isPracticeFocused: Bool { NSApp.isActive && window?.isKeyWindow == true && window?.firstResponder === self }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76 {
                tutorial?.receivePracticeReturn()
            } else if event.keyCode == 125 || event.keyCode == 126 {
                guard !options.isEmpty else { return }
                let delta = event.keyCode == 125 ? 1 : -1
                let current = selected.flatMap { id in options.firstIndex(where: { $0.0 == id }) }
                let index = current.map { ($0 + delta + options.count) % options.count }
                    ?? (delta > 0 ? 0 : options.count - 1)
                if options.indices.contains(index) { tutorial?.selectClarificationOption(options[index].0) }
            } else { super.keyDown(with: event) }
        }
        override func resignFirstResponder() -> Bool {
            tutorial?.practiceFocusLost()
            return super.resignFirstResponder()
        }
    }
}
