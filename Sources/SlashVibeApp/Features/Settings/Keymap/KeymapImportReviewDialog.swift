import SlashVibeApplication
import SwiftUI

struct KeymapImportReview {
    let data: Data
    let document: KeymapDocument
}

/// Preview before importing a mapping file: states that the whole current mapping will be replaced, lists how many single keys, combos, and scripts changed, and which rules will not take effect;
/// when scripts are present each is listed in full text, and import happens only after confirmation. The local `keymap.json` itself (hand-edited by the user, written by an Agent) does not go through here, and its scripts run directly.
struct KeymapImportReviewDialog: View {
    let review: KeymapImportReview
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var scripts: [KeymapScript] { review.document.scripts }
    private var issues: [KeymapIssue] { review.document.issues }

    var body: some View {
        let counts = SettingsButtonsChapter.counts(review.document)
        SVDialog(title: AppCopy.kmImportTitle, subtitle: AppCopy.kmImportReplaces,
                 width: scripts.isEmpty ? .medium : .large, height: scripts.isEmpty ? nil : nightScaled(620),
                 dismissOnScrim: false, onClose: onCancel) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Text(AppCopy.kmImportCounts(counts.singles, counts.combos, counts.scripts))
                    .font(Typography.body()).foregroundStyle(Theme.Colors.textPrimary)
                if !issues.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(AppCopy.kmImportSkipped(issues.count)).font(Typography.caption(.medium))
                            .foregroundStyle(Theme.Colors.warning)
                        ForEach(Array(issues.prefix(6).enumerated()), id: \.offset) { _, issue in
                            Text(AppCopy.kmRuleLine(issue.index, SettingsButtonsChapter.describe(issue.reason)))
                                .font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !scripts.isEmpty {
                    Text(AppCopy.kmImportScriptsHead).font(Typography.caption(.medium)).foregroundStyle(Theme.Colors.textSecondary)
                    Text(AppCopy.kmScriptReviewHint).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(scripts.enumerated()), id: \.offset) { _, script in
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            Text(SettingsButtonsChapter.scriptLanguageTitle(script.language))
                                .font(Typography.caption(.medium)).foregroundStyle(Theme.Colors.textMuted)
                            Text(script.source)
                                .font(Typography.mono())
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(Theme.Spacing.md)
                                .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).stroke(Theme.Colors.nightBorder, lineWidth: 1))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } footer: {
            SVOverlayButton(title: CreatorCopy.cancel, action: onCancel)
            SVOverlayButton(title: scripts.isEmpty ? AppCopy.kmImportConfirm : AppCopy.kmImportConfirmScripts,
                     kind: .primary, action: onConfirm)
        }
    }
}

struct KeymapScriptEdit {
    let trigger: KeymapTrigger
    let app: String?
    let initial: KeymapScript?
}

/// Write a script for a key: choose a language and write code directly. Multi-step actions are written in keymap.json.
struct KeymapScriptEditorDialog: View {
    let title: String
    let onCancel: () -> Void
    let onSave: (KeymapScript) -> Void
    @State private var language: KeymapScript.Language
    @State private var source: String

    init(edit: KeymapScriptEdit, onCancel: @escaping () -> Void, onSave: @escaping (KeymapScript) -> Void) {
        title = SettingsButtonsChapter.triggerTitle(edit.trigger)
        self.onCancel = onCancel
        self.onSave = onSave
        _language = State(initialValue: edit.initial?.language ?? .applescript)
        _source = State(initialValue: edit.initial?.source ?? "")
    }

    private var canSave: Bool {
        !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && source.count <= KeymapScript.maxLength
    }

    var body: some View {
        SVDialog(title: AppCopy.kmScriptDialogTitle(title), subtitle: AppCopy.kmScriptHint, onClose: onCancel) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSegmented(options: KeymapScript.Language.allCases.map { ($0, SettingsButtonsChapter.scriptLanguageTitle($0)) },
                            selection: $language)
                TextEditor(text: $source)
                    .font(Typography.mono())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .padding(Theme.Spacing.sm)
                    .frame(height: nightScaled(220))
                    .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).stroke(Theme.Colors.nightBorder, lineWidth: 1))
            }
        } footer: {
            SVOverlayButton(title: CreatorCopy.cancel, action: onCancel)
            SVOverlayButton(title: AppCopy.kmSave, kind: .primary, disabled: !canSave) {
                onSave(KeymapScript(language: language, source: source))
            }
        }
    }
}
