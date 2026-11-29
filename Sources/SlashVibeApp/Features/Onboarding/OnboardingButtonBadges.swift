import SwiftUI

/// Leader lines from each key up to its name and role, shown once on the keys
/// page. Physical keys read 3 · 2 · 1 from left to right.
struct OnboardingButtonBadges: View {
    let crop: CGRect

    private var keys: [(control: String, number: String, role: String)] {
        [("button1", "1", OnboardingCopy.keyRecord), ("button2", "2", OnboardingCopy.keySend),
         ("button3", "3", OnboardingCopy.keyCancel)]
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / crop.width, geometry.size.height / crop.height)
            let x = (geometry.size.width - crop.width * scale) / 2
            let y = (geometry.size.height - crop.height * scale) / 2
            let lineLength = Theme.Layout.night(36)
            ForEach(keys, id: \.control) { key in
                if let points = OnboardingControlHighlight.outlines[OnboardingControlHighlight.Pose.controller.rawValue]?[key.control] {
                    let xs = points.map { x + ($0[0] - crop.minX) * scale }
                    let top = points.map { y + ($0[1] - crop.minY) * scale }.min()!
                    let midX = (xs.min()! + xs.max()!) / 2
                    let color = Color.white.opacity(0.7)
                    Path { path in
                        path.move(to: CGPoint(x: midX, y: top - Theme.Layout.night(4)))
                        path.addLine(to: CGPoint(x: midX, y: top - lineLength))
                    }
                    .stroke(color, lineWidth: 1)
                    Circle().fill(color)
                        .frame(width: Theme.Layout.night(4), height: Theme.Layout.night(4))
                        .position(x: midX, y: top - Theme.Layout.night(4))
                    VStack(spacing: Theme.Layout.night(2)) {
                        Text(OnboardingCopy.keyLabel(key.number))
                            .font(Typography.onboarding(size: 14, weight: .medium))
                            .foregroundStyle(Color(hex: 0xE8EEF1))
                        Text(key.role)
                            .font(Typography.onboarding(size: 12))
                            .foregroundStyle(Theme.Colors.logoAccent)
                    }
                    .fixedSize()
                    .position(x: midX, y: top - lineLength - Theme.Layout.night(20))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
