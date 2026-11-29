import SlashVibeDomain
import SwiftUI

/// Summary status on the collapsed circle (pure-function projection, unit-testable): sessions waiting for you take priority, with a count;
/// otherwise a red dot for failures, a blue dot for working; nothing is shown if neither. Colors are the same as the card status dots.
enum IslandCollapsedStatus: Equatable, Sendable {
    case none
    case attention(count: Int)
    case failed
    case working

    static func summarize(_ cards: [IslandCard]) -> Self {
        let attention = cards.filter { $0.status == .needsApproval || $0.status == .needsAnswer }.count
        if attention > 0 { return .attention(count: attention) }
        if cards.contains(where: { $0.status == .failed }) { return .failed }
        if cards.contains(where: { $0.status == .working }) { return .working }
        return .none
    }
}

/// The mark shared by the collapsed circle and the expanded title bar: the brand slash is centered, and the status marker rides on the circle's upper-right 45° edge
/// (same as the avatar status dot), not covering the slash. Size and position are identical in both places; during open/close the circle fades out and the title bar fades in,
/// and the mark does not move.
struct IslandEmblem: View {
    let status: IslandCollapsedStatus
    let diameter: CGFloat

    /// The upper-right 45° point on the circumference, where the marker center is placed.
    private var markerCenter: CGPoint {
        let radius = diameter / 2
        let offset = radius * 0.7071
        return CGPoint(x: radius + offset, y: radius - offset)
    }

    var body: some View {
        ZStack {
            Image("NightBrandSlashDevice")
                .renderingMode(.template)
                .resizable()
                .frame(width: diameter * 0.235, height: diameter * 0.42)
                .foregroundStyle(Theme.Colors.logoAccent)
            marker
                .position(markerCenter)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var marker: some View {
        switch status {
        case .none:
            EmptyView()
        case .attention(let count):
            Text(verbatim: "\(count)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.Colors.islandSurface)
                .padding(.horizontal, 4)
                .frame(minWidth: 16, minHeight: 16)
                .background(Capsule(style: .continuous).fill(Theme.Colors.warning))
                .fixedSize()
        case .failed:
            dot(Theme.Colors.error)
        case .working:
            dot(Theme.Colors.meeting)
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }
}
