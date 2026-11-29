import SwiftUI

/// The only icon button: 28pt square (close, page turn, delete, play, download receipt, etc.), with the icon given by an asset name or SF Symbol.
/// When `hitSide` is greater than `frame`, the click hot area overflows around the center while layout still occupies only `frame` (dialog close button has a 40pt hot area and does not push up the title row);
/// the parent view must be able to receive clicks within the overflow range (not clipped).
struct SVIconButton: View {
    enum Icon {
        case asset(String)
        case symbol(String)
    }

    let icon: Icon
    var size: CGFloat = 16
    var frame: CGFloat = 28
    var hitSide: CGFloat? = nil
    let label: String
    var isDisabled = false
    let action: () -> Void

    init(asset: String, size: CGFloat = 16, frame: CGFloat = 28, hitSide: CGFloat? = nil, label: String,
         isDisabled: Bool = false, action: @escaping () -> Void) {
        self.icon = .asset(asset)
        self.size = size
        self.frame = frame
        self.hitSide = hitSide
        self.label = label
        self.isDisabled = isDisabled
        self.action = action
    }

    init(systemImage: String, frame: CGFloat = 28, hitSide: CGFloat? = nil, label: String,
         isDisabled: Bool = false, action: @escaping () -> Void) {
        self.icon = .symbol(systemImage)
        self.frame = frame
        self.hitSide = hitSide
        self.label = label
        self.isDisabled = isDisabled
        self.action = action
    }

    /// Close entry for windows, dialogs, and floating layers.
    static func close(label: String = L10n.Common.actionClose, frame: CGFloat = 28, hitSide: CGFloat = 40,
                      isDisabled: Bool = false, action: @escaping () -> Void) -> SVIconButton {
        SVIconButton(asset: "V2Close", size: 14, frame: frame, hitSide: hitSide, label: label,
                     isDisabled: isDisabled, action: action)
    }

    var body: some View {
        let side = max(hitSide ?? frame, frame)
        Color.clear
            .frame(width: frame, height: frame)
            .overlay {
                Button(action: action) {
                    SVIconButtonFace(icon: icon, size: size, frame: frame)
                        .frame(width: side, height: side)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.svPress)
                .focusable(false)
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.55 : 1)
                .accessibilityLabel(label).help(label)
            }
    }
}


private struct SVIconButtonFace: View {
    let icon: SVIconButton.Icon
    let size: CGFloat
    let frame: CGFloat
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Group {
            switch icon {
            case .asset(let name): SVIcon(asset: name, size: size)
            case .symbol(let name): Image(systemName: name).font(Typography.symbol(.caption, .semibold))
            }
        }
        .foregroundStyle(Theme.Colors.textMuted)
        .frame(width: frame, height: frame)
        .background(hovered && isEnabled ? Theme.Colors.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .onHover { hovered = $0 }
    }
}
