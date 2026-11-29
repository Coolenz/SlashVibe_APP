import SwiftUI

/// Read-only value on the right of a settings row: gray text, selectable and copyable. When it cannot be read the caller passes "Not available", not 0 or an empty string.
struct SVSettingsValue: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).foregroundStyle(Theme.Colors.textMuted).lineLimit(1).textSelection(.enabled)
    }
}
