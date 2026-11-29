import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct DictionaryNewWordButton: View {
    let title: String
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        SVPageButton(title: title, systemImage: "plus", primary: true, disabled: isDisabled, action: action)
    }

}
