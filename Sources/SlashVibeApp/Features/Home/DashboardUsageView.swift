import SlashVibeApplication
import SwiftUI

/// The existing monthly usage snapshot remains the source of truth. Its period
/// is independent of the review's 7/14/30-day record filter.
struct DashboardUsageView: View {
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var coordinator: HomeStatsCoordinator
    /// nil = records cannot be read, show "—".
    let completedCount: Int?
    let reviewDays: Int

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    private var speedValue: String {
        guard let stats = coordinator.monthlyStats, stats.voiceTotalDuration > 0 else { return "—" }
        return Int(Double(stats.voiceTotalWords) * 60 / stats.voiceTotalDuration)
            .formatted(.number.locale(interfaceLocale))
    }

    var body: some View {
        // Design mock V2Main: the two numbers each take 6 of the 12 columns.
        HStack(alignment: .top, spacing: Theme.Layout.pageGutter) {
            // Design mock Page v2 keeps only two numbers; the empty Token usage metric is removed per "do not write what the UI can explain".
            metric(CreatorCopy.dashboardCompleted, value: completedCount.map { $0.formatted(.number.locale(interfaceLocale)) } ?? "—")
            metric(CreatorCopy.dictationSpeed, value: speedValue == "—" ? "—" : "\(speedValue) WPM")
                .help(CreatorCopy.monthlyUsageHint)
        }.frame(height: n(72), alignment: .top)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            Text(value).font(Typography.display())
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.65).frame(height: n(52), alignment: .leading)
            Text(title).font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted).lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
