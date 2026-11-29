import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

struct PanelDragHandle: NSViewRepresentable {
    let clampsToVisibleScreen: Bool
    let onDoubleClick: (() -> Void)?
    let onDragEnded: (NSPoint) -> Void

    init(
        clampsToVisibleScreen: Bool = false,
        onDoubleClick: (() -> Void)? = nil,
        onDragEnded: @escaping (NSPoint) -> Void
    ) {
        self.clampsToVisibleScreen = clampsToVisibleScreen
        self.onDoubleClick = onDoubleClick
        self.onDragEnded = onDragEnded
    }

    func makeNSView(context: Context) -> DragHandleView {
        DragHandleView(
            clampsToVisibleScreen: clampsToVisibleScreen,
            onDoubleClick: onDoubleClick,
            onDragEnded: onDragEnded
        )
    }

    func updateNSView(_ nsView: DragHandleView, context: Context) {
        nsView.clampsToVisibleScreen = clampsToVisibleScreen
        nsView.onDoubleClick = onDoubleClick
        nsView.onDragEnded = onDragEnded
    }
}
