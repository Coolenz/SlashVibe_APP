import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

enum OnboardingPracticeBoard {
    /// Isolated tutorial fixtures, never account data or persisted usage.
    static var mockTokenMetrics: TokenMetricsSnapshot {
        .init(providers: [
            .init(tokenID: 1, provider: .codexApp, name: "Codex Demo",
                  billingKind: .fixed, health: .healthy, collapsedValue: 72,
                  expandedPrimaryValue: 72, expandedSecondaryValue: 85, unit: "%",
                  windowSeconds: 5 * 60 * 60, usesFallback: false, dataSource: "Onboarding mock"),
            .init(tokenID: 2, provider: .codexApp, name: "Usage Demo",
                  billingKind: .token, health: .healthy, collapsedValue: 128_000,
                  expandedPrimaryValue: 128_000, expandedSecondaryValue: 4_096_000,
                  unit: "tokens", usesFallback: false, dataSource: "Onboarding mock")
        ], selectedIndex: 0)
    }

    static func cards(
        submitted: String,
        confirmedRequest: Bool,
        selectedIndex: Int,
        content: OnboardingPracticeContent = .english,
        clarificationReady: Bool = false,
        selectedOptionID: UInt64? = nil
    ) -> [TaskCardSnapshot] {
        return [
            waitingCard(confirmed: confirmedRequest, selected: selectedIndex == 0, content: content, ready: clarificationReady, selectedOptionID: selectedOptionID),
            voiceCard(submitted: submitted, selected: selectedIndex == 1, content: content),
            TaskCardSnapshot(
                id: "onboarding-C",
                providerCode: .codexApp,
                title: "Keep the thread",
                boardState: .check,
                progressText: "DONE",
                promptText: "Stay in this review. SlashVibe should use the open file as context instead of making me paste it.",
                replyText: "Context is attached from the focused window. Naming, file paths, and the last dictation stay with this thread so the next sentence can continue it.",
                elapsedSeconds: 94,
                isSelected: selectedIndex == 2
            ),
            TaskCardSnapshot(
                id: "onboarding-D",
                providerCode: .claudeCode,
                title: "Remember how I speak",
                boardState: .idle,
                progressText: "IDLE",
                promptText: "Learn my voice. Prefer short engineering notes, keep function names, drop filler.",
                replyText: "Preference is idle until the next dictation. SlashVibe will polish toward concise notes and keep symbols intact.",
                isSelected: selectedIndex == 3
            ),
            TaskCardSnapshot(
                id: "onboarding-E",
                providerCode: .codexApp,
                title: "Display link dropped",
                boardState: .error,
                progressText: "ERROR",
                promptText: "The screen went dark while I was dictating a latency note.",
                replyText: "Voice capture is still on the Mac. Reconnect the screen to resume the same context. The last draft was not discarded.",
                elapsedSeconds: 12,
                isSelected: selectedIndex == 4
            ),
            TaskCardSnapshot(
                id: "onboarding-F",
                providerCode: .codexApp,
                title: "Unread device status",
                boardState: .idle,
                progressText: "UNKNOWN",
                promptText: "I cannot see whether the last voice turn landed.",
                replyText: "UNKNOWN is a lamp, not a lost recording. Open this card after the screen reports again. The draft stays in this conversation.",
                isSelected: selectedIndex == 5
            )
        ]
    }

    private static func waitingCard(confirmed: Bool, selected: Bool, content: OnboardingPracticeContent,
                                    ready: Bool, selectedOptionID: UInt64?) -> TaskCardSnapshot {
        let waitingID = TaskCardInteractionIdentifiers.waitingID(taskID: "onboarding-B",
            requestID: "onboarding-error-test", question: content.waitingContext)
        let options = content.clarificationOptions.enumerated().map { index, label in
            TaskCardInteractionOptionSnapshot(id: UInt64(9001 + index), label: label, kind: .normal)
        }
        let interaction = ready && !confirmed
            ? TaskCardInteractionSnapshot(
                kind: .waiting, waitingID: waitingID, question: content.waitingContext,
                options: options,
                waiting: TaskCardWaitingPresentation(
                    questionType: .singleChoice,
                    rightAction: .submitGroup,
                    draft: selectedOptionID.map { TaskCardWaitingDraft(selectedOptionIDs: [$0]) }))
            : TaskCardInteractionSnapshot(
                kind: .hostHandoff, waitingID: 0, question: "", options: [],
                waiting: TaskCardWaitingPresentation(questionType: .openOnMac, rightAction: .openOnMac))
        return TaskCardSnapshot(
            id: "onboarding-B",
            providerCode: .codexApp,
            title: content.waitingTitle,
            boardState: ready && !confirmed ? .input : .run,
            progressText: ready && !confirmed ? "WAITING" : "WORKING",
            promptText: content.waitingPrompt,
            replyText: confirmed
                ? content.confirmed
                : (ready ? content.waitingContext : content.waitingPrompt),
            interaction: interaction,
            elapsedSeconds: confirmed ? 8 : 0,
            isSelected: selected
        )
    }

    private static func voiceCard(submitted: String, selected: Bool, content: OnboardingPracticeContent) -> TaskCardSnapshot {
        let inserted = !submitted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return TaskCardSnapshot(
            id: "onboarding-A",
            providerCode: .codexApp,
            title: content.title,
            boardState: inserted ? .run : .check,
            progressText: inserted ? "WORKING" : "READY",
            promptText: content.prompt,
            replyText: inserted
                ? content.received + "\n\n" + submitted
                : content.context,
            interaction: TaskCardInteractionSnapshot(kind: .hostHandoff, waitingID: 0, question: "", options: []),
            elapsedSeconds: inserted ? 36 : 18,
            isSelected: selected
        )
    }
}
