import SwiftUI

struct AppCanvas<Content: View>: View {
    @ViewBuilder let content: Content
    /// The main window's menu overlay (`SVMenuButton`, `svContextMenu`) is drawn on this layer.
    @StateObject private var menuHost = SVMenuHost()

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Theme.Colors.shellBackground.ignoresSafeArea()
                content
                SVMenuLayer(host: menuHost)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .environment(\.nightCanvasSize, geometry.size)
            .environment(\.svMenuHost, menuHost)
            .coordinateSpace(name: "nightCanvas")
        }
    }
}

private struct SVCanvasSizeKey: EnvironmentKey {
    static let defaultValue: CGSize = .zero
}

extension EnvironmentValues {
    var nightCanvasSize: CGSize {
        get { self[SVCanvasSizeKey.self] }
        set { self[SVCanvasSizeKey.self] = newValue }
    }
}

/// A page-owned dialog covers and centres on the whole canvas, including the sidebar.
/// The standalone preview case uses its own available bounds.
struct SVWindowOverlay<Content: View>: View {
    @Environment(\.nightCanvasSize) private var canvasSize
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geometry in
            let isInCanvas = canvasSize != .zero
            let size = isInCanvas ? canvasSize : geometry.size
            let origin = isInCanvas ? geometry.frame(in: .named("nightCanvas")).origin : .zero
            content
                .frame(width: size.width, height: size.height)
                .offset(x: -origin.x, y: -origin.y)
        }
    }
}
