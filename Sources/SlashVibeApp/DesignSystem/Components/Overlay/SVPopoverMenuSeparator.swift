import SwiftUI

struct SVPopoverMenuSeparator: View {
    var body: some View {
        Rectangle().fill(Theme.Colors.popoverLine).frame(height: 1).padding(.horizontal, Theme.Spacing.xs).padding(.vertical, Theme.Spacing.xs)
    }
}
