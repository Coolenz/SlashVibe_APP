import SlashVibeDomain
import SwiftUI

/// Hairline separators between sections of the detail page.
struct RecordsDetailDivider: View {
    @Environment(\.locale) private var interfaceLocale
    var body: some View {
        let _ = interfaceLocale
        Rectangle()
            .fill(Theme.Colors.ruleSoft)
            .frame(height: 1)
    }
}
