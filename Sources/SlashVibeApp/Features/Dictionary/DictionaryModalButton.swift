import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct DictionaryModalButton: View {
    enum Style {
        case primary
        case secondary
    }

    let title: String
    let style: Style
    var isDisabled = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View { SVPageButton(title: title, primary: style == .primary, disabled: isDisabled, inDialog: true, action: action) }

}
