import SwiftUI

/// Input field in a settings row: the same width as a dropdown and the same height as the buttons in the row; it saves a moment after typing stops, and saves immediately on Return, loss of focus, or leaving the page.
/// With `isSecret` the field holds the saved value, SecureField masks it by default, and the eye button on the right toggles plain-text viewing;
/// a change (including submitting a clear) replaces the whole value.
struct SVSettingsTextField: View {
    let label: String
    /// The saved value; secrets are echoed too (masked by default).
    let value: String
    var isSecret = false
    var placeholder = ""
    var width: CGFloat = SVSelect.rowWidth
    let onCommit: (String) -> Void
    @State private var draft = ""
    @State private var revealsSecret = false
    @State private var pendingCommit: Task<Void, Never>?
    @FocusState private var focused: Bool

    /// How long after typing stops to autosave: on macOS clicking blank window space does not make the field give up focus, and with commit-on-blur only
    /// another control must be clicked to save.
    static let autosaveDelay: Duration = .milliseconds(600)

    var body: some View {
        field
            .textFieldStyle(.plain)
            .font(Typography.control())
            .foregroundStyle(Theme.Colors.textPrimary)
            .focused($focused)
            .padding(.leading, Theme.Spacing.md)
            .padding(.trailing, isSecret ? nightScaled(24) : Theme.Spacing.md)
            .frame(width: nightScaled(width), height: nightScaled(SVButtonStyle.height(.row)))
            .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small)
                .stroke(focused ? Theme.Colors.accentFill : Theme.Colors.nightBorder, lineWidth: focused ? 2 : 1))
            .overlay(alignment: .trailing) { revealToggle }
            .accessibilityLabel(label)
            .onAppear { draft = value }
            .onChange(of: value) { newValue in if !focused { draft = newValue } }
            .onSubmit(commit)
            .onChange(of: focused) { isFocused in if !isFocused { commit() } }
            .onChange(of: draft) { _ in scheduleCommit() }
            .onDisappear(perform: commit)
    }

    /// Save while typing: each change restarts the timer, and after `autosaveDelay` of stillness one commit is made.
    private func scheduleCommit() {
        pendingCommit?.cancel()
        guard focused else { return }
        pendingCommit = Task { @MainActor in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled else { return }
            commit()
        }
    }

    /// Masked and plain text share the same draft, so switching loses no input.
    @ViewBuilder
    private var field: some View {
        let prompt = placeholder.isEmpty ? AppCopy.settingNotSet : placeholder
        if isSecret, !revealsSecret {
            SecureField("", text: $draft, prompt: Text(prompt))
        } else {
            TextField("", text: $draft, prompt: Text(prompt))
        }
    }

    @ViewBuilder
    private var revealToggle: some View {
        if isSecret {
            Button {
                revealsSecret.toggle()
            } label: {
                Image(systemName: revealsSecret ? "eye.slash" : "eye")
                    .font(Typography.symbol(.caption))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
            .padding(.trailing, Theme.Spacing.sm)
            .help(revealsSecret ? AppCopy.settingSecretHide : AppCopy.settingSecretReveal)
            .accessibilityLabel(revealsSecret ? AppCopy.settingSecretHide : AppCopy.settingSecretReveal)
        }
    }

    private func commit() {
        pendingCommit?.cancel()
        pendingCommit = nil
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text != value { onCommit(text) }
    }
}
