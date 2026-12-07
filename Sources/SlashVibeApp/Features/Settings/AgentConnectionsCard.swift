import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// Settings › Agent connections: one row per agent, in `AgentProduct` order, as `AgentProduct.connection` says
/// (design/data-plane.md "Where an agent is registered").
struct AgentConnectionsCard: View {
    @EnvironmentObject private var appServices: AppServices

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(AppCopy.agentsGroup)
            SVSettingsCard {
                ForEach(AgentProduct.allCases, id: \.self) { product in
                    Group { rows(for: product) }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// The rows of one agent. An agent that connects through hooks has its switch row, and Codex's trust notice follows its row.
    @ViewBuilder
    private func rows(for product: AgentProduct) -> some View {
        switch product.connection {
        case .hooks(let provider):
            hooksRow(for: provider)
            if provider == .codex { codexTrustNotice }
        case .readOnly:
            grokBotToggleRow
        case .notShown:
            EmptyView()
        }
    }

    /// The switch row of an agent that connects through hooks: on = install hooks (take over events such as approval/questions),
    /// off = uninstall. To the left of the switch the row shows one thing: the spinner while a change is in flight, else the
    /// session status of a connected agent, else the failure reason of one that is off. Appearing or disappearing does not change
    /// the row height.
    private func hooksRow(for provider: HookIntegrationStore.Provider) -> some View {
        let store = appServices.hookIntegration
        return SVSettingsRow(title: provider.displayName, showsDivider: true) {
            if store.isInFlight(provider) {
                ProgressView().controlSize(.small)
            } else if store.isEnabled(provider), store.lastFailureText(for: provider) == nil {
                AgentSessionStatusWord(display: appServices.displayCoordinator,
                                       product: provider.dashboardProduct)
            } else if let failure = store.lastFailureText(for: provider), !store.isEnabled(provider) {
                // One line truncated with hover to see the full text: two lines would stretch this row.
                Text(failure).font(Typography.caption()).foregroundStyle(Theme.Colors.error)
                    .lineLimit(1).truncationMode(.tail).help(failure)
            }
            SVSwitch(isOn: Binding(get: { store.isEnabled(provider) }, set: { store.setEnabled($0, for: provider) }),
                     label: provider.displayName)
        }
    }

    /// Grok Bot: reads only the local conversation cache, installs no hook, and the switch takes effect immediately.
    private var grokBotToggleRow: some View {
        let store = appServices.hookIntegration
        return SVSettingsRow(title: "Grok Bot", hint: AppCopy.grokBotHint, hintBelow: true, showsDivider: false) {
            if store.grokBotEnabled {
                AgentSessionStatusWord(display: appServices.displayCoordinator, product: .grokBot)
            }
            SVSwitch(isOn: Binding(get: { store.grokBotEnabled }, set: { store.setGrokBotEnabled($0) }),
                     label: "Grok Bot")
        }
    }

    /// Codex trust pending: amber row + retry (copy shared with the onboarding page).
    @ViewBuilder
    private var codexTrustNotice: some View {
        let store = appServices.hookIntegration
        if store.codexTrustPendingReason != nil {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.waitOrange)
                Text(L10n.AppOnboarding.onboardingAgentCodexTrustPending)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.waitOrange)
                Spacer(minLength: 8)
                SVSmallButton(title: L10n.AppOnboarding.onboardingAgentCodexTrustRetry) {
                    store.retryCodexTrust()
                }
            }
            .padding(.vertical, Theme.Spacing.md)
        }
    }
}

private extension HookIntegrationStore.Provider {
    /// The agent whose cards on the device dashboard mean that this provider has sessions. Codex has one encoding for the
    /// desktop app and one for the CLI, and both cards carry the Codex product. OpenCode has no row and no card.
    var dashboardProduct: AgentProduct {
        switch self {
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .openCode: .openCode
        }
    }
}

/// Status word to the left of each Agent connection row's switch (final wording): the device dashboard has sessions of that Agent → "Connected · N sessions", otherwise → "Not detected".
/// It cannot be read before the dashboard snapshot is generated; no status word is written, and "Not detected" is not used as a stand-in.
private struct AgentSessionStatusWord: View {
    @ObservedObject var display: DisplayCoordinator
    let product: AgentProduct

    var body: some View {
        if let cards = display.screenSnapshot.lastSnapshot?.taskBoard?.cards {
            let count = cards.count { $0.agentProduct == product }
            Text(count > 0 ? AppCopy.agentConnected(count) : AppCopy.agentNotDetected)
                .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
        }
    }
}
