import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

/// Place inside the feed's content so its native scroll view uses a compact
/// overlay scroller rather than reserving a gutter beside the record cards.
struct RecordsScrollAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ view: MarkerView, context: Context) {
        view.applyAppearance()
    }

    final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyAppearance()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            applyAppearance()
        }

        func applyAppearance() {
            guard let scrollView = enclosingScrollView else { return }
            scrollView.scrollerStyle = .overlay
            scrollView.verticalScroller?.controlSize = .small
            scrollView.autohidesScrollers = true
        }
    }
}
