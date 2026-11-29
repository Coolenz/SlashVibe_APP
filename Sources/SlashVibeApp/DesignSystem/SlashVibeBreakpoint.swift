import SwiftUI

enum SlashVibeBreakpoint: Equatable {
    case compact
    case regular
    case wide

    static func current(width: CGFloat) -> SlashVibeBreakpoint {
        if width < 900 { return .compact }
        if width <= 1_200 { return .regular }
        return .wide
    }
}

private struct SlashVibeBreakpointKey: EnvironmentKey {
    static let defaultValue: SlashVibeBreakpoint = .regular
}

extension EnvironmentValues {
    var slashVibeBreakpoint: SlashVibeBreakpoint {
        get { self[SlashVibeBreakpointKey.self] }
        set { self[SlashVibeBreakpointKey.self] = newValue }
    }
}

struct SlashVibeBreakpointReader<Content: View>: View {
    @ViewBuilder let content: (SlashVibeBreakpoint) -> Content

    var body: some View {
        GeometryReader { proxy in
            content(SlashVibeBreakpoint.current(width: proxy.size.width))
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}
