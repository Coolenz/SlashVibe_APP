import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

enum FloatingPanelAnchor: Equatable {
    case topCenter(offset: CGFloat)
    case upperCenter(verticalFraction: CGFloat)
    case topRight(horizontal: CGFloat, top: CGFloat)
    case bottomRight(margin: CGFloat)
}
