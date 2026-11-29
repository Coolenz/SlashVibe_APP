import SwiftUI

struct FloatingCardShell<Content: View>: View {
    var width: CGFloat = 400
    var showsDragHandle: Bool = false
    var onDragEnded: ((CGPoint) -> Void)? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if showsDragHandle, let onDragEnded {
                dragHandle(onDragEnded: onDragEnded)
            }
            content
        }
        .floatingPanelSurface(width: width)
    }

    private func dragHandle(onDragEnded: @escaping (CGPoint) -> Void) -> some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(Theme.Colors.rule)
                .frame(
                    width: FloatingPanelTokens.dragHandleWidth,
                    height: FloatingPanelTokens.dragHandleHeight
                )
                .opacity(0.9)

            PanelDragHandle(onDragEnded: onDragEnded)
                .frame(height: FloatingPanelTokens.dragHitHeight)
                .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Spacing.sm)
    }
}
