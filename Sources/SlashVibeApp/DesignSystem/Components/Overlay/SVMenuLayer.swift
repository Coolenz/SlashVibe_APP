import AppKit
import SwiftUI

/// Floating layer at the top level of `AppCanvas`: transparent hit layer (click outside to close) + menu panel, expanding downward, and upward when near the window bottom.
/// Expand and collapse use the same motion as the avatar menu (`OverlayMotion.popoverProgress`), stretching out from the side of the trigger control.
struct SVMenuLayer: View {
    @ObservedObject var host: SVMenuHost
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { canvas in
            ZStack(alignment: .topLeading) {
                if let request = host.request {
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001).contentShape(Rectangle())
                            .onTapGesture { host.dismiss() }
                            .accessibilityHidden(true)
                        SVMenuPositioned(request: request, canvas: canvas.size) { host.dismiss() }
                    }
                    .frame(width: canvas.size.width, height: canvas.size.height, alignment: .topLeading)
                    // Switching to another menu requires re-measuring the height and re-expanding; it cannot reuse the previous menu's view.
                    .id(request.id)
                    .transition(OverlayMotion.popoverProgress(reduceMotion: reduceMotion))
                }
            }
            // The transition carries its own duration and easing; here the menu open/close only triggers the transition.
            .animation(reduceMotion ? nil : OverlayMotion.popoverIn, value: host.request?.id)
        }
    }
}


private struct SVMenuPositioned: View {
    let request: SVMenuHost.Request
    let canvas: CGSize
    let close: () -> Void
    @State private var height: CGFloat = 0
    @Environment(\.popoverPresentation) private var presentation

    var body: some View {
        let gap = nightScaled(4)
        let x = min(max(nightScaled(8), request.edge == .leading ? request.anchor.minX : request.anchor.maxX - request.width),
                    canvas.width - request.width - nightScaled(8))
        let below = request.anchor.maxY + gap
        let opensUp = below + height > canvas.height - nightScaled(8)
        let y = opensUp ? max(nightScaled(8), request.anchor.minY - gap - height) : below
        request.content
            .frame(width: request.width, alignment: .leading)
            .popoverReveal(progress: presentation ?? 1, from: opensUp ? .bottom : .top)
            .background(GeometryReader { proxy in
                Color.clear.onAppear { height = proxy.size.height }
                    .onChange(of: proxy.size.height) { height = $0 }
            })
            .background(SVModalEscapeAnchor(onEscape: close))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(request.label)
            .offset(x: x, y: y)
            .opacity(height > 0 ? 1 : 0)
    }
}
