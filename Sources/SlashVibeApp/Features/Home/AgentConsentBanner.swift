import SwiftUI

/// Asks once on a fresh install whether to connect Claude Code and Codex: their configs are not written before a choice is made.
/// Observes only `HookIntegrationStore`, not forwarded through AppServices.
struct AgentConsentBanner: View {
    @ObservedObject var store: HookIntegrationStore

    var body: some View {
        if store.needsDecision {
            HStack(alignment: .center, spacing: Theme.Spacing.xxl) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(AppCopy.agentConsentTitle).font(Typography.control(.medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text(AppCopy.agentConsentHint).font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Final: two small card buttons (`.db-btn`), with "Connect" in solid green.
                SVButton(title: AppCopy.agentConsentLater, size: .compact) { store.decide(connect: false) }
                SVButton(title: AppCopy.agentConsentConnect, size: .compact, variant: .primary) { store.decide(connect: true) }
            }
            .padding(.horizontal, Theme.Spacing.lg).padding(.vertical, Theme.Spacing.md)
            .background(Theme.Colors.accentFill.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(Theme.Colors.accentFill.opacity(0.3), lineWidth: 1))
        }
    }
}
