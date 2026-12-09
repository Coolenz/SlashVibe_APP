import AppKit
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Session card (styled like the plugin management page card: `cardFill` background, `cardBorder` stroke, corner radius 12).
/// Collapsed: header (title + status row) + persistent `you:` row + single-line agent message (+ working chips/todo).
/// Expanded: the same body tree — the agent message is shown in full, with the viewport capped at 120pt and scrolling internally;
/// chips/todo fade out, and the detail area extends from the top edge the way the main window collapses in place (`disclosureReveal`),
/// with the header arrow rotating in the same transaction.
/// Expand/collapse = a single measured accordion: the body tree stays resident, and height changes are tweened to an explicit height after the accordion measures the natural
/// height; content is top-aligned and clipped, so the message "grows" downward from its first line without shifting.
/// The full-text layout is warmed up on hover (ready before the click, so expanding does not reflow); when not hovered / during resize it falls back to a single-line
/// lightweight representation, so a collapsed card does not keep a resident full-text layout → resize does not stutter. In the expanded state the scrollbar is always shown (it appears on overflow).
struct IslandSessionCard: View {
    let card: IslandCard
    /// Expanded state (decided by the parent according to expandedCardID).
    let isExpanded: Bool
    let highlighted: Bool
    /// Disabled during Resize and Island surface open/close, to avoid stacking multiple layers of layout animation.
    let animatesExpansion: Bool
    let onHoverChange: (Bool) -> Void
    let onToggleExpand: () -> Void
    let onJump: () -> Void
    let onApprove: (ApprovalRequest) -> Void
    let onDeny: (ApprovalRequest) -> Void
    let onApproveForSession: (ApprovalRequest) -> Void
    let onApproveAll: () -> Void
    let onSubmitQuestion: (QuestionRequest, [QuestionAnswer]) -> Void
    /// Skip an async question locally: collapse the card without producing an answer or closing the card (the question stays pending, with the turn terminal state as a fallback).
    let onSkipQuestion: (QuestionRequest) -> Void
    let onSubmitPlanApproval: (PlanApprovalRequest, String, String?) -> Void
    let onSubmitUserActionDismissal: (UserActionRequest) -> Void

    @State private var answerSelection: [QuestionID: QuestionOptionID] = [:]
    @State private var answerFreeText: [QuestionID: String] = [:]
    @State private var answerMulti: [QuestionID: Set<QuestionOptionID>] = [:]
    /// Feedback input for the Plan approval revise option (kept separate from question freeText so they do not contaminate each other).
    @State private var planFeedback: String = ""
    /// Single-line message height: the collapsed full-text viewport is clipped to a single line by this, equal in height to the `lineLimit(1)` single line —
    /// when hover warm-up switches the representation the card height does not change (no shift) and no second line of glyphs leaks out. Measured with a
    /// single line of text in the same font, not estimated from the font size.
    @State private var messageLineHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            // The you: row is persistent (visible both collapsed and expanded, and does not close with the accordion).
            userPromptLine

            // Single body tree + single accordion: the message keeps a resident full-text layout (collapsed, the viewport is clipped by the exact line height
            // to a single line; expanded, the viewport is capped at 120pt and scrolls internally; the same Text does not reflow);
            // height tweens with the natural height change, content is top-aligned + clipped — expanding reveals the full text downward from the message's first line,
            // with no second view.
            IslandMeasuredAccordion(heightAnimation: bodyAnimation) {
                bodyTree
            }
        }
        .padding(Theme.Spacing.md)
        .background {
            ZStack {
                cardShape.fill(Theme.Colors.cardFill)
                if highlighted || isExpanded {
                    cardShape.fill(Theme.Colors.hoverFill)
                }
            }
            // The whole card (including the inner padding and the whitespace between rows) can be clicked to expand / collapse; buttons, input fields and selectable text inside the card are on top and take click priority.
            .contentShape(cardShape)
            .onTapGesture(perform: onToggleExpand)
        }
        .overlay(cardShape.strokeBorder(Theme.Colors.cardBorder, lineWidth: 1))
        .contentShape(cardShape)
        .onHover(perform: onHoverChange)
        .animation(reduceMotion ? nil : IslandMotion.hover, value: highlighted)
    }

    private var bodyAnimation: Animation? {
        guard animatesExpansion else { return nil }
        return IslandMotion.card(expanding: isExpanded, reduceMotion: reduceMotion)
    }

    // MARK: - Header

    /// Title row: title + unread dot, on the right duration (Working only) · jump · expand arrow; status row: dot + status · provider · project.
    /// Jump uses a Button to swallow the click; the rest of the area expands on click.
    private var header: some View {
        IslandCardHeaderLines(
            providerLabel: card.providerLabel,
            directory: card.displayDirectory,
            displayTitle: card.displayTitle,
            workStartedAt: card.workStartedAt,
            accountQuota: card.accountQuota,
            approvalBadgeText: card.approvalBadgeText,
            hasUnread: card.hasUnread,
            status: card.status
        ) {
            IslandJumpButton(
                destination: card.jumpDestination,
                accessibilityLabel: card.jumpAnchor?.islandJumpAccessibilityLabel
                    ?? "Source session is not currently reachable"
            ) {
                onJump()
            }
            .fixedSize()

            // The same arrow as the main window's in-place collapse: points down when collapsed, rotates to up when expanded, in the same transaction as the detail.
            SVIcon(asset: "V2ChevronDown", size: nightScaled(14))
                .foregroundStyle(Theme.Colors.textMuted)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .animation(bodyAnimation, value: isExpanded)
        }
        .frame(minHeight: 32)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleExpand)
    }

    // MARK: - Collapsed summary

    /// Persistent `you: <prompt>` row: shown on all cards both collapsed and expanded, slightly dimmer (`textMuted`).
    @ViewBuilder
    private var userPromptLine: some View {
        if let row = IslandCompactSummary.userRow(for: card) {
            summaryLine(row.text, tone: .user)
        }
    }

    // MARK: - Single body tree

    /// Collapsed and expanded share one body tree (a single accordion measures the natural height and tweens an explicit height):
    /// - The agent message of a session card: **switches to the resident full-text layout on hover/expand** (collapsed, the viewport is clipped
    ///   by the exact line height to a single line; expanded, the viewport is capped at 120pt and scrolls internally); warmed up before the click → expanding only changes
    ///   the container height (Text does not reflow, clicking open does not stutter). When not hovered / during resize it falls back to the `lineLimit(1)`
    ///   single line, so a collapsed card does not keep a resident full-text layout.
    /// - Collapsed-only working chips / todo rows fade out in place; the expanded-only detail area extends from the top edge the in-place collapse way
    ///   and fades in.
    @ViewBuilder
    private var bodyTree: some View {
        VStack(alignment: .leading, spacing: 0) {
            sessionAgentMessage

            if isExpanded {
                expandedDetail
                    .transition(OverlayMotion.disclosureReveal(reduceMotion: bodyAnimation == nil))
            } else {
                compactExtras
                    .transition(.opacity)
            }
        }
        .animation(bodyAnimation, value: isExpanded)
    }

    /// The session card's agent message itself: **the same Text keeps a resident full-text layout** (laid out once on mount/hover,
    /// expanding triggers no reflow → clicking open does not stutter). Collapsed = the viewport at the exact line height (`messageLineHeight`)
    /// clips it to a single line (scrolling disabled, scrollbar hidden, no second line leaks out); expanded = the viewport is capped at 120pt
    /// and scrolls internally, with the scrollbar always shown. During resize / surface open/close it falls back to the `lineLimit(1)` single-line
    /// lightweight representation — a collapsed card has no resident full-text layout, each width event reflows only one line, and resize does not stutter.
    @ViewBuilder
    private var sessionAgentMessage: some View {
        if let row = IslandCompactSummary.sessionAgentRow(for: card) {
            Group {
                if animatesExpansion, messageLineHeight > 0, isExpanded || highlighted {
                    fullMessage(row)
                } else {
                    collapsedLine(row)
                }
            }
            .background(alignment: .topLeading) {
                // Actual line height of a single line in the same font (see `messageLineHeight`).
                Text(verbatim: "Ag")
                    .font(Typography.control())
                    .lineLimit(1)
                    .fixedSize()
                    .hidden()
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { messageLineHeight = proxy.size.height }
                                .onChange(of: proxy.size.height) { messageLineHeight = $0 }
                        }
                    }
                    .accessibilityHidden(true)
            }
        }
    }

    /// Lightweight collapsed representation: single-line truncation, no ScrollView, no full-text layout.
    private func collapsedLine(_ row: IslandCompactSummary.Row) -> some View {
        Text(row.text)
            .font(Typography.control())
            .foregroundStyle(tone(for: row.tone).color)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.top, Theme.Spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)
    }

    /// Resident full-text representation: hover warms up the full-text layout; collapsed it is clipped by the exact line height to a single line (no second line of glyphs leaks,
    /// same height as the single-line representation → switching does not shift), expanded it is capped at 120pt and scrolls internally. The scrollbar is shown along with the expanded state
    /// (`.visible`) — it appears stably whenever the reply overflows, with no timing state.
    private func fullMessage(_ row: IslandCompactSummary.Row) -> some View {
        ScrollView {
            Text(row.text)
                .font(Typography.control())
                .foregroundStyle(tone(for: row.tone).color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(maxHeight: isExpanded ? 120 : messageLineHeight)
        .scrollDisabled(!isExpanded)
        .scrollIndicators(isExpanded ? .visible : .hidden)
        .padding(.top, Theme.Spacing.xs)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleExpand)
    }

    /// Collapsed-only extra rows: when a working card has no progress narration, fall back to tools/subs labels; when there is a task
    /// list, append a step summary row.
    @ViewBuilder
    private var compactExtras: some View {
        if case .working = card.body, !IslandCompactSummary.hasWorkingAgentRow(for: card) {
            workingChips
        }

        if case .working = card.body,
           let todoList = card.todoList,
           let current = todoList.currentItem {
            todoListSummaryLine(todoList, currentItem: current)
                .padding(.top, Theme.Spacing.xs)
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleExpand)
        }
    }

    /// Expanded-only detail: the permission / question + buttons of approval / answer cards,
    /// and the activity area of session cards (tasks / tools / subagents).
    @ViewBuilder
    private var expandedDetail: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch card.body {
            case .approval(let body):
                approvalBody(body)
                activitySections
            case .planApproval(let body):
                planApprovalBody(body)
                activitySections
            case .answer(let body):
                answerBody(body)
                activitySections
            case .userAction(let body):
                userActionBody(body)
                activitySections
            case .working, .ready:
                activitySections
            case .completed, .failed:
                activitySections
            case .aborted:
                // Unreachable: an aborted card is projected as IDLE (body = .ready) and has no separate detail body.
                EmptyView()
            }
        }
    }

    private func tone(for tone: IslandCompactSummary.Tone) -> SummaryTone {
        switch tone {
        case .user: return .user
        case .agent: return .reply
        case .error: return .error
        }
    }

    private enum SummaryTone {
        case user
        case reply
        case error

        var color: Color {
            switch self {
            case .user: return Theme.Colors.textMuted
            case .reply: return Theme.Colors.textSecondary
            case .error: return Theme.Colors.error
            }
        }
    }

    private func summaryLine(_ text: String, tone: SummaryTone) -> some View {
        Text(text)
            .font(Typography.caption())
            .foregroundStyle(tone.color)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.top, Theme.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)
    }

    /// Tools / subagents count labels for a working card with no progress narration (same as the home page entry block: `nightControl` background, corner radius 8).
    @ViewBuilder
    private var workingChips: some View {
        let chips = workingChipLabels
        if !chips.isEmpty {
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                    HStack(spacing: Theme.Spacing.xs) {
                        IslandStatusDot(color: chip.color)
                        Text(chip.text)
                            .font(Typography.caption(.medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xxs)
                    .background(
                        Theme.Colors.nightControl,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    )
                }
                Spacer(minLength: 0)
            }
            .padding(.top, Theme.Spacing.sm)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)
        }
    }

    private func todoListSummaryLine(
        _ todoList: IslandTodoList,
        currentItem: IslandTodoItem
    ) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text("\(todoList.completedCount)/\(todoList.items.count)")
                .font(Typography.caption(.medium))
                .foregroundStyle(Theme.Colors.textMuted)
                .monospacedDigit()
            Text(currentItem.content)
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(1)
        }
    }

    private struct ChipLabel {
        var text: String
        var color: Color
    }

    private var workingChipLabels: [ChipLabel] {
        var chips: [ChipLabel] = []
        if card.toolCount > 0 {
            chips.append(ChipLabel(text: "tools ×\(card.toolCount)", color: PresenceStatus.working.islandStatusColor))
        }
        if card.subagentCount > 0 {
            chips.append(ChipLabel(text: "subs ×\(card.subagentCount)", color: Theme.Colors.planLite))
        }
        return chips
    }

    // MARK: - Expanded detail

    /// Multiple parallel approvals of the same session are merged into this card: the in-card session-level approve-all row
    /// (shown when ≥ 2 approvals can be written back). The activity area (tools + tasks + subagents) is appended once after the body by
    /// `expandedDetail`, and is not rendered again here.
    /// sourceOnly approvals (no write-back channel) show a hint, coexisting with approvable items without covering them.
    @ViewBuilder
    private func approvalBody(_ body: IslandApprovalBody) -> some View {
        if body.approveAllCount >= 2 {
            VStack(alignment: .leading, spacing: 0) {
                sectionDivider
                IslandApproveAllBar(count: body.approveAllCount) {
                    onApproveAll()
                }
            }
        }
    }

    /// User action details: reminders to "handle elsewhere" such as MCP forms / original-app verification.
    /// Server attribution + explanation + destination hint; the main action is completed via the card header jump to the corresponding place.
    private func userActionBody(_ body: IslandUserActionBody) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            sectionDivider
            IslandSectionLabel(title: AppCopy.islandUserAction)

            ForEach(body.items) { item in
                userActionItem(item)
            }
        }
    }

    private func userActionItem(_ item: IslandUserActionItem) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(item.request.server)
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
            Text(item.request.prompt.message)
                .font(Typography.control())
                .foregroundStyle(Theme.Colors.textPrimary)
                .textSelection(.enabled)
            if let detail = item.request.prompt.detail {
                Text(detail)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
            }
            HStack(spacing: Theme.Spacing.sm) {
                Text(userActionDestinationHint(item.request.prompt.destination))
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                Spacer(minLength: Theme.Spacing.sm)
                if item.canDismiss {
                    // A single button consumes the default action derived by Domain (form→Decline, original-app
                    // verification→Cancel), and the two actions are not mixed.
                    SVButton(
                        title: item.request.defaultDismissalAction == .decline ? "Decline" : "Cancel",
                        size: .compact,
                        variant: .danger
                    ) {
                        onSubmitUserActionDismissal(item.request)
                    }
                    .focusable(false)
                }
            }
        }
    }

    private func userActionDestinationHint(_ destination: UserActionPrompt.Destination) -> String {
        switch destination {
        case .mainWindow:
            return AppCopy.islandContinueInWindow
        case .nativeApp:
            return AppCopy.islandFinishVerification
        }
    }

    /// Plan approval details: shows the plan body + the provider's native response options.
    /// Claude `.writeBack` shows multiple actions in the adapter's declared order and wording (clicking submits
    /// the corresponding responseOptionKey); Codex `.sourceOnly` shows no guessed options, only a hint to handle it in the corresponding
    /// agent. Does not enter Approve All.
    private func planApprovalBody(_ body: IslandPlanApprovalBody) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            sectionDivider
            IslandSectionLabel(title: AppCopy.islandPlan)

            ForEach(body.items) { item in
                planApprovalItem(item)
            }
        }
    }

    @ViewBuilder
    private func planApprovalItem(_ item: IslandPlanApprovalItem) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            ScrollView {
                if let plan = item.request.prompt.plan {
                    Text(plan)
                        .font(Typography.control())
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else {
                    Text(AppCopy.islandPlanUnavailable)
                        .font(Typography.control())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 120)
            .scrollIndicators(.visible)

            if item.canWriteBack {
                VStack(spacing: Theme.Spacing.xs) {
                    ForEach(item.request.responseOptions, id: \.key) { option in
                        if option.allowsFeedback {
                            planReviseControls(item: item, option: option)
                        } else {
                            SVButton(title: option.title, size: .compact, variant: .secondary, fillsWidth: true) {
                                onSubmitPlanApproval(item.request, option.key, nil)
                            }
                            .focusable(false)
                        }
                    }
                }
            } else {
                hostOnlyHint
            }
        }
    }

    /// revise option: feedback input field + submit button (no submit without feedback — Domain validation requires feedback).
    private func planReviseControls(
        item: IslandPlanApprovalItem,
        option: PlanApprovalResponseOption
    ) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            islandTextField(option.title, text: $planFeedback) {
                submitPlanRevision(item: item, option: option)
            }
            SVButton(title: AppCopy.islandSend, size: .compact, variant: .secondary) {
                submitPlanRevision(item: item, option: option)
            }
            .focusable(false)
        }
    }

    private func submitPlanRevision(item: IslandPlanApprovalItem, option: PlanApprovalResponseOption) {
        let trimmed = planFeedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSubmitPlanApproval(item.request, option.key, trimmed)
        planFeedback = ""
    }

    private func answerBody(_ body: IslandAnswerBody) -> some View {
        let questions = body.request.prompt.questions
        let answeredCount = questions.filter { body.answeredQuestions[$0.id] != nil }.count
        let hasPartialAnswers = answeredCount > 0 && answeredCount < questions.count
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            sectionDivider
            HStack(spacing: Theme.Spacing.sm) {
                IslandSectionLabel(title: AppCopy.islandQuestion)
                if hasPartialAnswers {
                    Text(AppCopy.islandAnswered(answeredCount, questions.count))
                        .font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textMuted)
                }
            }

            ForEach(Array(questions.enumerated()), id: \.element.id) { _, question in
                if let answer = body.answeredQuestions[question.id] {
                    // Answered questions collapse into small gray rows: question text + submitted answer, and no more input.
                    HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                        Image(systemName: "checkmark.circle")
                            .font(Typography.symbol(.caption))
                            .foregroundStyle(Theme.Colors.textMuted)
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            Text(question.text)
                                .font(Typography.control())
                                .foregroundStyle(Theme.Colors.textMuted)
                            Text(answer)
                                .font(Typography.caption())
                                .foregroundStyle(Theme.Colors.textMuted)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onToggleExpand)
                } else {
                    Text(question.text)
                        .font(Typography.control(.medium))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onToggleExpand)
                    questionControls(question)
                }
            }

            HStack(spacing: Theme.Spacing.sm) {
                if !body.canWriteBack {
                    hostOnlyHint
                }
                Spacer(minLength: 0)
                // Skip only collapses this card: applies to both read-only (CLI) and write-back-capable (GUI).
                if isAsyncQuestion(body.request) {
                    SVButton(title: AppCopy.islandSkip, size: .compact, variant: .secondary) {
                        onSkipQuestion(body.request)
                    }
                    .focusable(false)
                }
                if body.canWriteBack {
                    SVButton(
                        title: isAsyncQuestion(body.request)
                            ? (hasPartialAnswers ? "Submit remaining" : "Submit answered")
                            : "Submit",
                        size: .compact,
                        variant: .primary
                    ) {
                        submitAnswers(for: body.request)
                    }
                    .focusable(false)
                }
            }
        }
    }

    /// Single-select / multi-select options use the main window's menu rows (`SVMenuRow`: hover background, checkmark when selected),
    /// placed in a list block on the `nightControl` background.
    @ViewBuilder
    private func questionControls(_ question: QuestionItem) -> some View {
        switch question.answerMode {
        case .freeText:
            islandTextField(AppCopy.islandAnswerPlaceholder, text: freeTextBinding(question.id))
        case .singleChoice(let options):
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                optionList(options.map { option in
                    SVMenuItem(
                        title: option.label,
                        isSelected: answerSelection[question.id] == option.id
                    ) {
                        answerSelection[question.id] = option.id
                    }
                })
                if let selected = answerSelection[question.id],
                   let option = options.first(where: { $0.id == selected }),
                   option.allowsFreeform {
                    islandTextField(AppCopy.islandTypeAnswer, text: freeTextBinding(question.id))
                }
            }
        case .multipleChoice(let options):
            optionList(options.map { option in
                SVMenuItem(
                    title: option.label,
                    isSelected: answerMulti[question.id, default: []].contains(option.id)
                ) {
                    if answerMulti[question.id, default: []].contains(option.id) {
                        answerMulti[question.id]?.remove(option.id)
                    } else {
                        answerMulti[question.id, default: []].insert(option.id)
                    }
                }
            })
        }
    }

    private func optionList(_ items: [SVMenuItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                SVMenuRow(item: item, action: item.action)
            }
        }
        .padding(Theme.Spacing.xxs)
        .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }

    /// Input field (same as the main window's night input `.lg-in`: stroke, corner radius 8; the background uses `nightControl` so it is visible on the card background).
    private func islandTextField(
        _ placeholder: String,
        text: Binding<String>,
        onSubmit: @escaping () -> Void = {}
    ) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(Typography.control())
            .foregroundStyle(Theme.Colors.textPrimary)
            .onSubmit(onSubmit)
            .padding(.horizontal, Theme.Spacing.sm)
            .frame(height: nightScaled(30))
            .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .strokeBorder(Theme.Colors.nightBorder, lineWidth: 1)
            )
    }

    private var hostOnlyHint: some View {
        Text(AppCopy.islandHandleInHost)
            .font(Typography.caption())
            .foregroundStyle(Theme.Colors.textMuted)
    }

    private func freeTextBinding(_ questionID: QuestionID) -> Binding<String> {
        Binding(
            get: { answerFreeText[questionID] ?? "" },
            set: { answerFreeText[questionID] = $0 }
        )
    }

    /// Async question (message anchor): allows submitting only the filled questions; sync questions require the whole group.
    private func isAsyncQuestion(_ request: QuestionRequest) -> Bool {
        if case .assistantMessage = request.anchor { return true }
        return false
    }

    private func submitAnswers(for request: QuestionRequest) {
        var answers: [QuestionAnswer] = []
        for question in request.prompt.questions {
            do {
                let value: QuestionAnswerValue?
                switch question.answerMode {
                case .freeText:
                    let text = (answerFreeText[question.id] ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    value = text.isEmpty ? nil : .text(text)
                case .singleChoice(let options):
                    guard let selected = answerSelection[question.id] else {
                        value = nil
                        break
                    }
                    let freeform = options.first(where: { $0.id == selected })?.allowsFreeform == true
                        ? answerFreeText[question.id]
                        : nil
                    value = .singleChoice(
                        optionID: selected,
                        freeformText: freeform?.isEmpty == true ? nil : freeform
                    )
                case .multipleChoice:
                    let selected = answerMulti[question.id] ?? []
                    value = selected.isEmpty
                        ? nil
                        : .multipleChoice(optionIDs: selected, freeformText: nil)
                }
                if let value {
                    answers.append(try QuestionAnswer(question: question, value: value))
                }
            } catch {
                return
            }
        }
        // Async questions submit only the filled questions (a partial submission is valid, and empty answers are never reported);
        // sync questions keep whole-group submission: if any question is unfilled, nothing is submitted.
        if isAsyncQuestion(request) {
            guard !answers.isEmpty else { return }
        } else {
            guard answers.count == request.prompt.questions.count else { return }
        }
        onSubmitQuestion(request, answers)
        for answer in answers {
            answerSelection.removeValue(forKey: answer.questionID)
            answerFreeText.removeValue(forKey: answer.questionID)
            answerMulti.removeValue(forKey: answer.questionID)
        }
    }

    @ViewBuilder
    private var activitySections: some View {
        if let todoList = card.todoList {
            VStack(alignment: .leading, spacing: 0) {
                sectionDivider
                todoListSection(todoList)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)
        }
        if !card.tools.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionDivider
                IslandToolsSection(
                    tools: card.tools,
                    onApprove: onApprove,
                    onDeny: onDeny,
                    onApproveForSession: onApproveForSession
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)
        }
        if !card.subagents.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionDivider
                IslandSubagentsSection(subagents: card.subagents)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)
        }
    }

    @ViewBuilder
    private func todoListSection(_ todoList: IslandTodoList) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            IslandSectionLabel(title: AppCopy.islandTasks)
            if let summary = todoList.summary {
                Text(summary)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(todoList.items) { item in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                    todoStatusMark(item.status)
                    Text(item.content)
                        .font(Typography.control())
                        .foregroundStyle(
                            item.status == .completed ? Theme.Colors.textMuted : Theme.Colors.textPrimary
                        )
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func todoStatusMark(_ status: TodoItemStatus) -> some View {
        let side = nightScaled(12)
        switch status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(Typography.symbol(.caption))
                .foregroundStyle(Theme.Colors.logoAccent)
                .frame(width: side, height: side)
        case .inProgress:
            Circle()
                .strokeBorder(PresenceStatus.working.islandStatusColor, lineWidth: 1.5)
                .frame(width: side, height: side)
        case .pending:
            Circle()
                .strokeBorder(Theme.Colors.ink4, lineWidth: 1.5)
                .frame(width: side, height: side)
        }
    }

    /// Section divider (same as the home page card `hairline`: `nightBorder` 1pt).
    private var sectionDivider: some View {
        Rectangle()
            .fill(Theme.Colors.nightBorder)
            .frame(height: 1)
            .padding(.vertical, Theme.Spacing.md)
    }
}
