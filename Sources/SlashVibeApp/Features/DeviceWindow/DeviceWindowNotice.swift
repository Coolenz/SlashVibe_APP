import SwiftUI

func deviceWindowNotice(_ text: String, symbol: String) -> some View {
    VStack(spacing: Theme.Spacing.sm) {
        Image(systemName: symbol).font(Typography.symbol(.chapterTitle, .light))
        Text(text).font(Typography.caption()).multilineTextAlignment(.center)
    }
    .foregroundStyle(Color.white.opacity(0.7))
    .padding(.horizontal, Theme.Spacing.xxl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.black)
}
