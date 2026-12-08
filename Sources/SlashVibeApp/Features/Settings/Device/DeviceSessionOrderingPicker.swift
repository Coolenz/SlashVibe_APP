import SlashVibeApplication
import SlashVibeDomain
import SwiftUI
import SlashVibeDeviceProtocols

/// Settings › Device › Session list ordering: on the left the device screen's real firmware picture (showing only the screen, not the body or keys), on the right three radio options.
/// The picture is drawn by the firmware rendering library, and only builds that carry it have the left part (`build_app.sh --firmware-screen`).
/// The screen holds five sample sessions, whose order is computed by `AgentMonitorDisplayProjection`, which actually orders sessions for the device,
/// so whichever way is chosen, what is seen here is the order on the device. For layout see the Next device settings final (NextDevice).
struct DeviceSessionOrderingPicker: View {
    @Binding var ordering: AgentSessionOrdering
    /// Screen width; the height is converted from the device's 800 × 480.
    private static let screenWidth: CGFloat = 360

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.xxl) {
            if let renderer = DeviceFirmwareRenderer.shared {
                DeviceScreenFrame {
                    DeviceFirmwareScreen(renderer: renderer, board: DeviceSessionSamples.board(ordering: ordering))
                }
                .frame(width: nightScaled(Self.screenWidth))
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(AgentSessionOrdering.allCases.enumerated()), id: \.element) { index, option in
                    optionRow(option, showsDivider: index < AgentSessionOrdering.allCases.count - 1)
                }
                Spacer(minLength: nightScaled(12))
                Text(AppCopy.sessionOrderingHint)
                    .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Theme.Spacing.lg)
    }

    private func optionRow(_ option: AgentSessionOrdering, showsDivider: Bool) -> some View {
        let selected = option == ordering
        return Button {
            ordering = option
        } label: {
            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                Circle()
                    .strokeBorder(selected ? Theme.Colors.accentFill : Theme.Colors.textMuted, lineWidth: 1.5)
                    .background(Circle().fill(selected ? Theme.Colors.accentFill : .clear).padding(Theme.Spacing.xs))
                    .frame(width: nightScaled(16), height: nightScaled(16))
                    .padding(.top, Theme.Spacing.xxs)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(Self.title(option)).font(Typography.body(.medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text(Self.detail(option)).font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Theme.Spacing.sm)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if showsDivider { Rectangle().fill(Theme.Colors.divider).frame(height: 1) }
            }
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    static func title(_ ordering: AgentSessionOrdering) -> String {
        switch ordering {
        case .needsYouFirst: AppCopy.orderingNeedsYouFirst
        case .freshness: AppCopy.orderingFreshness
        case .newestResponse: AppCopy.orderingNewestResponse
        }
    }

    static func detail(_ ordering: AgentSessionOrdering) -> String {
        switch ordering {
        case .needsYouFirst: AppCopy.orderingNeedsYouFirstDetail
        case .freshness: AppCopy.orderingFreshnessDetail
        case .newestResponse: AppCopy.orderingNewestResponseDetail
        }
    }
}

/// Five sample sessions used by the simulated screen (fixed times, so the arrangement is stable).
enum DeviceSessionSamples {
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func board(ordering: AgentSessionOrdering) -> TaskBoardSnapshot {
        let presences = [
            presence("login", .claudeCode, AppCopy.sampleSessionLogin, startedMinutesAgo: 50, lastMinutesAgo: 3, kind: .waiting),
            presence("report", .codex, AppCopy.sampleSessionReport, startedMinutesAgo: 6, lastMinutesAgo: 1, kind: .working),
            presence("settings", .claudeCode, AppCopy.sampleSessionSettings, startedMinutesAgo: 90, lastMinutesAgo: 8, kind: .completed),
            presence("migration", .codex, AppCopy.sampleSessionMigration, startedMinutesAgo: 35, lastMinutesAgo: 12, kind: .failed),
            presence("readme", .claudeCode, AppCopy.sampleSessionReadme, startedMinutesAgo: 240, lastMinutesAgo: 120, kind: .completed),
        ]
        let snapshot = AgentMonitorSnapshot(presences: Dictionary(uniqueKeysWithValues: presences.map { ($0.id, $0) }))
        // One finished an hour ago counts as "idle", the same as on the device.
        // Memory starts 40 minutes ago: the two rounds started after that (weekly report script, database migration) are fresh, used to show the fresh group.
        var memory = SessionListOrderingMemory(startedAt: now.addingTimeInterval(-40 * 60))
        memory.observe(presences, now: now)
        var board = AgentMonitorDisplayProjection(readyCompletionAfter: now.addingTimeInterval(-3_600), ordering: ordering,
                                                 memory: memory)
            .makeTaskBoard(from: snapshot, generatedAt: now)
        board.tokenMetrics = sampleMetrics
        return board
    }

    /// Sample quota for the top bar: the same form as the account quota the app actually sends down (subscription, 5H / 7D remaining percentage, see
    /// `AgentQuotaTokenMetricsProjection.accountMetric`), without usage-based spend. The values are samples.
    private static let sampleMetrics = TokenMetricsSnapshot(providers: [
        sampleQuota(tokenID: 1, provider: .codexApp, name: "Codex", fiveHours: 82, sevenDays: 61),
        sampleQuota(tokenID: 2, provider: .claudeCode, name: "Claude", fiveHours: 55, sevenDays: 9),
    ])

    private static func sampleQuota(tokenID: UInt64, provider: AgentProvider, name: String,
                                    fiveHours: Double, sevenDays: Double) -> TokenProviderMetricSnapshot {
        TokenProviderMetricSnapshot(tokenID: tokenID, provider: provider, name: name, billingKind: .fixed,
                                    health: fiveHours <= 30 ? .degraded : .healthy,
                                    collapsedValue: fiveHours, expandedPrimaryValue: fiveHours,
                                    expandedSecondaryValue: sevenDays, unit: "%", windowSeconds: 5 * 60 * 60,
                                    usesFallback: false, dataSource: "sample")
    }

    private enum Kind { case waiting, working, completed, failed }

    private static func presence(_ key: String, _ product: AgentProduct, _ title: String,
                                 startedMinutesAgo: Double, lastMinutesAgo: Double, kind: Kind) -> AgentPresence {
        let sessionID = SessionID(product: product, productSessionID: "sample-\(key)")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-\(key)")
        let started = now.addingTimeInterval(-startedMinutesAgo * 60)
        let last = now.addingTimeInterval(-lastMinutesAgo * 60)
        var activities: [TurnActivity] = []
        if kind == .waiting {
            let requestKey = "approval-\(key)"
            let request = ApprovalRequest(
                id: UserInputID(turnID: turnID, kind: .approval, requestKey: requestKey),
                requestedAt: last, toolActivityKey: requestKey, responseCapability: .sourceOnly,
                prompt: ApprovalPrompt(operation: .shell(command: "true")))
            activities = [.userInput(UserInputActivity(request: .approval(request)))]
        }
        let state: TurnState
        switch kind {
        case .waiting, .working: state = .working(lastActivityAt: last)
        case .completed: state = .completed(TurnCompletion(text: nil, endedAt: last))
        case .failed: state = .failed(TurnCompletion(text: nil, endedAt: last))
        }
        return AgentPresence(
            session: SessionDescriptor(id: sessionID, title: title),
            turns: [turnID: Turn(id: turnID, startedAt: started, taskPrompt: title,
                                 activityLog: TurnActivityLog(turnID: turnID, activities: activities), state: state)],
            surface: .gui)
    }
}
