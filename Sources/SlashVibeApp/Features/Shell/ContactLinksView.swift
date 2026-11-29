import SlashVibeDeviceProtocols
import SwiftUI

/// Official support destinations. Opening Gmail only composes a message;
/// the user sends it in their browser.
struct ContactLinksView: View {
    var onOpen: () -> Void = {}
    var compact = false
    @Environment(\.locale) private var interfaceLocale
    @State private var openFailed = false

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(CreatorCopy.contactEmail).foregroundStyle(Theme.Colors.textSecondary)
                Spacer(minLength: compact ? 12 : 24)
                SVLink(title: SupportLinks.email + " ↗") { open(SupportLinks.gmailCompose) }
                    .help(CreatorCopy.openInGmail)
                    .accessibilityLabel(SupportLinks.email + ", " + CreatorCopy.openInGmail)
            }
            .frame(minHeight: compact ? 32 : 46)

            HStack {
                Text("Discord").foregroundStyle(Theme.Colors.textSecondary)
                Spacer(minLength: compact ? 12 : 24)
                SVLink(title: CreatorCopy.joinDiscord + " ↗") { open(SupportLinks.discord) }
            }
            .frame(minHeight: compact ? 32 : 46)

            ReservedMessageLine(text: openFailed ? CreatorCopy.contactOpenFailed : nil)
                .padding(.bottom, Theme.Spacing.md)
        }
        .font(compact ? Typography.caption() : Typography.body())
    }

    // Do not use the completion overload of openURL: on macOS the callback runs on a LaunchServices internal queue,
    // and Swift 6 performs a main-thread isolation check at closure entry, asserting and crashing. NSWorkspace opens synchronously and returns success or failure.
    private func open(_ url: URL) {
        let accepted = NSWorkspace.shared.open(url)
        openFailed = !accepted
        if accepted { onOpen() }
    }
}
