import SwiftUI

/// Message that appears only after an action (validation error, open failure, sample notice).
/// It takes the same line height whether or not a message is shown; appearing and disappearing change only opacity and do not push surrounding controls;
/// in centered pages and dialogs, adding a line would make the whole block jump up and down.
struct ReservedMessageLine: View {
    let text: String?
    var color: Color = Theme.Colors.error
    var lines: Int = 1

    var body: some View {
        Text(text ?? " ")
            .font(Typography.caption())
            .foregroundStyle(color)
            .lineLimit(lines, reservesSpace: true)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(text ?? "")
            .opacity(text == nil ? 0 : 1)
            .accessibilityHidden(text == nil)
            .animation(.easeOut(duration: 0.15), value: text)
    }
}
