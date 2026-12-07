import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// A read-only projection of persisted records. Example prompts never enter the activity feed.
struct DashboardPageView: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @EnvironmentObject private var appServices: AppServices
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var coordinator: DictationHistoryCoordinator
    @ObservedObject var dictionary: UserDictionaryCoordinator
    @ObservedObject var device: DisplayCoordinator
    let homeStats: HomeStatsCoordinator
    let contentWidth: CGFloat
    let onNavigate: (NavItemID) -> Void
    var onViewRecord: (UUID) -> Void = { _ in }
    @StateObject private var permissions = OnboardingPermissionMonitor()
    @AppStorage(AppPreferenceKeys.Dashboard.reviewDays, store: AppPreferenceStore.current) private var savedReviewDays = 7
    private var days: Int { [7, 14, 30].contains(savedReviewDays) ? savedReviewDays : 7 }
    @State private var loadFailed = false
    @State private var hasLoaded = false
    /// Records are still in their first read: empty states such as "No input yet" would be false at this point, so leave blank and show them after the read finishes, to avoid a flash of the empty state.
    private var awaitingFirstLoad: Bool { !hasLoaded && coordinator.snapshot.records.isEmpty }

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    private var records: [DictationRecord] {
        let start = Date().addingTimeInterval(-Double(days) * 86400)
        return coordinator.snapshot.records.filter { $0.createdAt >= start && $0.createdAt <= Date() }
            .sorted { $0.createdAt > $1.createdAt }
    }
    private var delivered: [DictationRecord] { records.filter { $0.status == .delivered } }
    private var recentRecords: [DictationRecord] { Array(delivered.dropFirst().prefix(2)) }
    private var applicationUsage: [(source: DictationSourceContext, count: Int)] {
        let sources = delivered.compactMap(\.sourceContext)
        let groups = Dictionary(grouping: sources, by: \.sourceFilterID)
        return groups.values.compactMap { group in
            group.first.map { (source: $0, count: group.count) }
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.source.sourceFilterID < $1.source.sourceFilterID
        }.prefix(6).map { $0 }
    }
    private var hasMissingPermission: Bool {
        #if DEBUG
        // Presentation-only preview; never changes or impersonates system permission state.
        if ProcessInfo.processInfo.environment["SLASHVIBE_UI_PREVIEW"] == "dashboard-authorized" { return false }
        #endif
        return permissions.microphone != .granted || !permissions.accessibilityGranted || !permissions.screenRecordingGranted
    }

    var body: some View {
        Group {
            let _ = interfaceLocale
            GeometryReader { geometry in
                let availableWidth = min(contentWidth, geometry.size.width) - 2 * Theme.Layout.pageMarginH
                let wideLayout = availableWidth >= n(600)
                ScrollView(.vertical, showsIndicators: false) {
                    PageContainer {
                        VStack(alignment: .leading, spacing: n(20)) {
                            header
                            if hasMissingPermission { permissionBanner }
                            AgentConsentBanner(store: appServices.hookIntegration)
                            usageReview
                            recordsPreview(wide: wideLayout, width: availableWidth)
                            // The permission cards take up space, and the home page stays one screen: when permissions are missing the personal dictionary is not shown.
                            if !hasMissingPermission { dictionaryPreview }
                        }
                        .foregroundStyle(Theme.Colors.textPrimary)
                    }
                }
            }
            .background(Theme.Colors.mainBackground)
            .task {
                permissions.startPolling(showsSettingsGuide: true)
                do {
                    try await coordinator.load()
                    try await dictionary.load()
                } catch { loadFailed = true }
                hasLoaded = true
            }
            .onDisappear { permissions.stopPolling() }
        }
        .debugUIHotReloadable()
    }

    private var header: some View {
        SVPageHeader(title: CreatorCopy.dashboard) {
            HStack(spacing: n(0)) {
                SVMenuButton(accessibilityLabel: CreatorCopy.lastDays(days), minWidth: 160, sections: {
                    [SVMenuSection(items: [7, 14, 30].map { value in
                        SVMenuItem(title: CreatorCopy.lastDays(value), isSelected: value == days) { savedReviewDays = value }
                    })]
                }) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(CreatorCopy.lastDays(days))
                        SVIcon(asset: "NightChevron", size: n(12))
                    }
                }
                .focusable(false)
                .fixedSize().frame(height: n(27))
            }
        } trailing: {
            DashboardDeviceStatus(device: device, power: appServices.txPowerCoordinator)
                .font(Typography.body())
        }
    }

    private var usageReview: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            Text(AppCopy.usage)
                .font(Typography.sectionTitle())
                .foregroundStyle(Theme.Colors.textMuted)
                .frame(height: n(24))
            hairline
            DashboardUsageView(coordinator: homeStats, completedCount: loadFailed || awaitingFirstLoad ? nil : delivered.count, reviewDays: days)
            hairline
            HStack {
                Text(AppCopy.topApps)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                Spacer()
                SVLink(title: AppCopy.viewAll) { onNavigate(.records) }.fixedSize()
            }
            // Design mock V2Main: the two columns of frequently used apps each take 6 columns.
            HStack(alignment: .top, spacing: Theme.Layout.pageGutter) {
                if awaitingFirstLoad {
                    Color.clear.frame(height: 0)
                } else if applicationUsage.isEmpty {
                    Text(CreatorCopy.noSourceApplications)
                        .font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textMuted)
                } else {
                    applicationColumn(Array(applicationUsage.prefix(3)))
                    applicationColumn(Array(applicationUsage.dropFirst(3)))
                }
            }
            .frame(minHeight: n(104), alignment: .top)
        }
        .padding(.horizontal, Theme.Spacing.xxl).padding(.bottom, Theme.Spacing.xs)
    }

    private func applicationColumn(_ applications: [(source: DictationSourceContext, count: Int)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(applications.enumerated()), id: \.element.source.sourceFilterID) { index, item in
                if index > 0 { hairline }
                HStack(spacing: Theme.Spacing.sm) {
                    SourceApplicationIcon(source: item.source, size: n(16))
                        .frame(width: n(16), height: n(16))
                    Text(item.source.sourceDisplayName)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: n(8))
                    Text(item.count.formatted(.number.locale(interfaceLocale))).fixedSize()
                }
                .font(Typography.control(.medium))
                .frame(height: n(34))
            }

        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recordsPreview(wide: Bool, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            cardHeading(CreatorCopy.records, icon: "DashboardRecords", link: AppCopy.viewAll) {
                onNavigate(.records)
            }
            hairline
            if wide {
                // Design mock V2Main: the latest item takes 7 columns and recent inputs take 5 (12 columns inside the card).
                HStack(alignment: .top, spacing: Theme.Layout.pageGutter) {
                    latestInput.frame(maxWidth: .infinity, alignment: .leading)
                    recentInputs.frame(width: Theme.Layout.pageSpan(5, contentWidth: width - 2 * Theme.Spacing.xxl))
                }
            } else {
                latestInput
                recentInputs
            }
        }
        .padding(.horizontal, Theme.Spacing.xxl).padding(.vertical, Theme.Spacing.xl)
        .background(Theme.Colors.dashboardCardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private var latestInput: some View {
        Group {
            if let latest = delivered.first {
                Button { onViewRecord(latest.id) } label: {
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        recordSource(latest)
                        Text(latest.polishedText ?? latest.rawText)
                            .font(Typography.chapterTitle())
                            .lineSpacing(n(2)).lineLimit(3, reservesSpace: true).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: n(136), alignment: .topLeading)
                    .contentShape(Rectangle())
                }.buttonStyle(.svSurface(8, outset: 8)).focusable(false)
            } else {
                Text(loadFailed ? CreatorCopy.notRetrieved : awaitingFirstLoad ? "" : CreatorCopy.noInput)
                    .font(Typography.body())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, minHeight: n(136), alignment: .topLeading)
            }
        }
    }

    private func recordSource(_ record: DictationRecord) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            SourceApplicationLabel(source: record.sourceContext, showsScene: false, iconSize: n(16))
                .font(Typography.control(.medium))
            Text(record.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(interfaceLocale)))
                .font(Typography.caption())
        }
        .foregroundStyle(Theme.Colors.textMuted)
        .lineLimit(1).truncationMode(.tail).frame(height: n(22), alignment: .leading)
    }

    private var recentInputs: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(CreatorCopy.dashboardRecentInputs)
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
            ForEach(Array(recentRecords.enumerated()), id: \.element.id) { index, record in
                if index > 0 { hairline }
                Button { onViewRecord(record.id) } label: {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        recordSource(record)
                        Text(record.polishedText ?? record.rawText)
                            .font(Typography.body(.medium))
                            .lineLimit(1).truncationMode(.tail)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.svSurface(8, outset: 8)).focusable(false)
            }
            if recentRecords.isEmpty && !awaitingFirstLoad {
                Text(CreatorCopy.noInput).font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // Shared height: heading 24 + divider 1 + content 32 + gaps 24 + insets 40.
    private var compactCardHeight: CGFloat { n(121) }

    private var dictionaryPreview: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            cardHeading(CreatorCopy.dictionary, icon: "DashboardDictionary", link: AppCopy.viewAll) {
                onNavigate(.dictionary)
            }
            hairline
            HStack(spacing: Theme.Spacing.xxl) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                    Text(dictionary.snapshot.entries.count.formatted(.number.locale(interfaceLocale)))
                        .font(Typography.chapterTitle())
                    Text(AppCopy.wordsUnit)
                        .font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textMuted)
                }.fixedSize()
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(Array(dictionary.snapshot.entries.prefix(3))) { entry in
                        Text(entry.word).font(Typography.caption())
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.horizontal, Theme.Spacing.sm).frame(height: n(28))
                            .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    }
                }
                Spacer(minLength: 0)
            }.frame(height: n(32))
        }
        .padding(.horizontal, Theme.Spacing.xxl).padding(.vertical, Theme.Spacing.xl)
        .frame(height: compactCardHeight)
        .background(Theme.Colors.dashboardCardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private var hairline: some View {
        Rectangle().fill(Theme.Colors.nightBorder).frame(height: n(1))
    }

    private func cardHeading(_ title: String, icon: String, link: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            SVIcon(asset: icon, size: n(20))
            Text(title).font(Typography.sectionTitle())
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: n(4))
            SVLink(title: link, action: action).fixedSize()
        }.foregroundStyle(Theme.Colors.textMuted).frame(height: n(24))
    }

    /// Permission turned off: one row per missing permission, with icon + purpose description + authorize button.
    private var permissionBanner: some View {
        VStack(alignment: .leading, spacing: n(12)) {
            HStack(spacing: n(10)) {
                SVIcon(asset: "DashboardPermissionDot", size: n(9), template: false)
                Text(CreatorCopy.missingPermissions)
                    .font(Typography.sectionTitle(.medium))
                    .lineLimit(1)
            }.frame(height: n(24), alignment: .leading)
            HStack(spacing: n(32)) {
                if permissions.microphone != .granted {
                    permissionAction(OnboardingCopy.microphone, hint: CreatorCopy.permissionMicrophoneHint,
                                     icon: "DashboardMicrophone", action: permissions.requestMicrophone)
                }
                if !permissions.accessibilityGranted {
                    permissionAction(OnboardingCopy.accessibility, hint: CreatorCopy.permissionInsertionHint,
                                     icon: "DashboardAccessibility", action: permissions.openAccessibilitySettings)
                }
                if !permissions.screenRecordingGranted {
                    permissionAction(OnboardingCopy.screen, hint: CreatorCopy.permissionContextHint,
                                     icon: "DashboardScreenRecording", action: permissions.openScreenRecordingSettings)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, n(24))
        .padding(.vertical, n(20))
        .frame(height: compactCardHeight)
        .background(Theme.Colors.logoAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: n(12)))
    }

    private func permissionAction(_ title: String, hint: String, icon: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: n(10)) {
            SVIcon(asset: icon, size: n(20))
            VStack(alignment: .leading, spacing: n(3)) {
                Text(title).font(Typography.body(.medium))
                Text(hint).font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textSecondary)
            }.lineLimit(1).truncationMode(.tail)
            Spacer(minLength: n(8))
            Button(action: action) {
                Text(CreatorCopy.permissionAuthorize)
                    .font(Typography.control(.medium))
                    .frame(width: n(96), height: n(36))
                    .contentShape(Capsule())
            }
            .buttonStyle(OnboardingGlowButtonStyle(capsule: true, completed: false))
            .frame(width: n(96), height: n(36))
            .focusable(false)
        }.frame(maxWidth: .infinity, minHeight: n(40))
    }

}
