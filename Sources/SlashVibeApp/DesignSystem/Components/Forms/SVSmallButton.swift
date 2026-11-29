import SwiftUI

/// Small button in a settings row (`.st-btn`): appearance and state are unified by `SVButton`.
struct SVSmallButton: View {
    enum Kind { case normal, accent, danger }
    let title: String
    var kind: Kind = .normal
    var disabled = false
    let action: () -> Void

    var body: some View {
        SVButton(title: title, size: .row,
                 variant: kind == .accent ? .accent : kind == .danger ? .danger : .secondary,
                 disabled: disabled, action: action)
    }
}
