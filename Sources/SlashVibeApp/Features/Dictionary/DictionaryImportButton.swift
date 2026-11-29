import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import SwiftUI
import UniformTypeIdentifiers

/// The "Import" entry in the dictionary page header: ghost style, visually secondary to the "New word" primary action.
struct DictionaryImportButton: View {
    @Environment(\.locale) private var interfaceLocale
    let title: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let _ = interfaceLocale
        SVPageButton(title: title, systemImage: "square.and.arrow.down", action: action)
    }
}
