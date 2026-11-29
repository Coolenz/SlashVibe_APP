import SlashVibeDomain
import SwiftUI

/// Compact brand slashes, driven directly by the captured RMS samples.
struct RecordingSlashBeams: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let samples: [AudioLevelSample]
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(0..<9, id: \.self) { index in
                    let length = RecordingOverlayMotion.beamLength(index: index, samples: samples)
                    BrandSlashBeam(length: length, thickness: 5.6 * 0.8 * VoiceCapsule.referenceScale)
                        .fill(Color(hex: 0x72FF47))
                        .frame(width: 24, height: 48)
                        .position(x: geometry.size.width / 2 + CGFloat(index - 4) * 12.5 * 0.8 * VoiceCapsule.referenceScale,
                                  y: geometry.size.height / 2)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: length)
                }
            }
        }
        .accessibilityHidden(true)
        .debugUIHotReloadable()
    }
}

struct BrandSlashBeam: Shape {
    var length: CGFloat
    let thickness: CGFloat
    var animatableData: CGFloat {
        get { length }
        set { length = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let shift = length / (2 * tan(69.65 * .pi / 180))
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: center.x + shift - thickness / 2, y: center.y - length / 2))
        path.addLine(to: CGPoint(x: center.x + shift + thickness / 2, y: center.y - length / 2))
        path.addLine(to: CGPoint(x: center.x - shift + thickness / 2, y: center.y + length / 2))
        path.addLine(to: CGPoint(x: center.x - shift - thickness / 2, y: center.y + length / 2))
        path.closeSubpath()
        return path
    }
}
