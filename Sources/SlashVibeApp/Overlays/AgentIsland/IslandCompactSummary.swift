/// Collapsed card chat preview summary (pure-function projection, unit-testable).
///
/// Every card carries a persistent `you: <prompt>`
/// row (slightly dimmer, `textMuted`); a session card has an agent row below it (reply / error / latest progress narration,
/// slightly brighter, `textSecondary`). In the collapsed state, approval / answer cards have only the you: row, with permission /
/// question placed directly in the expanded detail; ready cards likewise have only the you: row. When a working card has no progress narration,
/// the view falls back to the tools/subs chips.
enum IslandCompactSummary {
    enum Tone: Equatable {
        /// `you:` user row: persistent, slightly dimmer (`textMuted`).
        case user
        /// Agent progress/reply row: slightly brighter (`textSecondary`).
        case agent
        /// Error row (agent row of a failed card).
        case error
    }

    struct Row: Equatable {
        let text: String
        let tone: Tone
    }

    /// Persistent you: row (shown on all cards both collapsed and expanded; empty when there is no prompt).
    /// The prompt has the harness attachment wrapper stripped per product through `AgentUserPromptDisplay`.
    static func userRow(for card: IslandCard) -> Row? {
        guard let prompt = card.taskPrompt else { return nil }
        let displayText = AgentUserPromptDisplay.userPromptText(for: card.product, from: prompt)
        return Row(text: AppCopy.islandYou(displayText), tone: .user)
    }

    /// The agent row of a session card (the collapsed single line and the expanded full text share the same text/tone).
    static func sessionAgentRow(for card: IslandCard) -> Row? {
        switch card.body {
        case .completed(let reply):
            return Row(text: reply, tone: .agent)
        case .failed(let error):
            return Row(text: error, tone: .error)
        case .working:
            guard let progress = card.turnProgressText else { return nil }
            return Row(text: progress, tone: .agent)
        case .approval, .planApproval, .answer, .userAction, .ready, .aborted:
            return nil
        }
    }

    /// Whether a working card in the collapsed state already has an agent progress row (if not, the view falls back to chips).
    static func hasWorkingAgentRow(for card: IslandCard) -> Bool {
        guard case .working = card.body else { return false }
        return card.turnProgressText != nil
    }
}
