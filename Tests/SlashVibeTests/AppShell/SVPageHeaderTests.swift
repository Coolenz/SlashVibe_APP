import AppKit
import SwiftUI
import Testing
@testable import SlashVibeApp

/// The text initializer and the ViewBuilder initializer are two entry points of the same component: main-window pages use the former to assemble the metadata row,
/// the device page in Settings uses the latter for custom content; the two must lay out identically, or the same header has different heights on different pages.
@Suite(.serialized)
@MainActor
struct SVPageHeaderTests {
    @Test
    func textInitMatchesViewBuilderInit() {
        let text = NSHostingView(rootView: SVPageHeader(title: "\u{6807}\u{9898}", metadata: "\u{5143}\u{6570}\u{636E}", trailing: "\u{8BF4}\u{660E}"))
        let builder = NSHostingView(rootView: SVPageHeader(title: "\u{6807}\u{9898}") {
            HStack {
                Text("\u{5143}\u{6570}\u{636E}")
                Spacer()
                Text("\u{8BF4}\u{660E}")
            }
        } trailing: {
            EmptyView()
        })

        #expect(abs(text.fittingSize.height - builder.fittingSize.height) < 0.5)
        #expect(abs(text.fittingSize.width - builder.fittingSize.width) < 0.5)
    }

    /// `NSHostingView.fittingSize` rounds up to whole points, so the height falls between the shared constant and 1 point above it.
    @Test
    func headerKeepsTheSharedHeadingHeight() {
        let header = NSHostingView(rootView: SVPageHeader(title: "\u{6807}\u{9898}", metadata: "\u{5143}\u{6570}\u{636E}"))
        let height = header.fittingSize.height
        let shared = Theme.Layout.mainPageHeaderHeight

        #expect(height >= shared)
        #expect(height <= shared + 1)
    }
}
