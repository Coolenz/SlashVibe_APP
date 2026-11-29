import SlashVibeDomain
import SwiftUI

struct RecordsDotLabel: View {

    @Environment(\.locale) private var interfaceLocale
    let text: String
    let color: Color

    var body: some View {
        let _ = interfaceLocale
        HStack(spacing: Theme.Spacing.xs) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(text)
                .font(Typography.micro(.medium))
                .foregroundStyle(color)
        }
        .fixedSize()
    }
}
