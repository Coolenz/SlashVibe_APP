import SlashVibeApplication
import SwiftUI

/// Main-window-level update notice overlay: the bubble sits on top of the sidebar and main panel, does not enter the sidebar layout,
/// and showing or dismissing it changes no container size; it stays until the user acts (Update Now / Remind Me Later / Close).
struct UpdateNoticeOverlay: View {

    @Environment(\.locale) private var interfaceLocale
    @EnvironmentObject private var appServices: AppServices
    @AppStorage(AppPreferenceKeys.Update.snoozedNoticeIdentity, store: AppPreferenceStore.current) private var snoozedNoticeIdentity = ""

    var onUpdate: (UpdateBadgeKind) -> Void

    /// The bubble is horizontally centered in the sidebar column with symmetric side margins; the bottom edge leaves the sidebar's 44 bottom inset,
    /// the 20 footer icon height, and the 16 gap to the bubble.
    private static let bottomInset: CGFloat = Theme.Layout.night(44 + 20 + 16)

    /// Notice candidate not yet ignored; the ignore memory for "show once per version" is stored under this key, and the same identity no longer pops up automatically.
    private var activeNotice: UpdateBadgeStore.UpdateNotice? {
        guard let notice = appServices.updateBadgeStore.notice,
              notice.identity != snoozedNoticeIdentity
        else { return nil }
        return notice
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let notice = activeNotice {
                UpdateNoticeBubble(
                    title: notice.kind == .app
                        ? CreatorCopy.updateNoticeTitleApp
                        : CreatorCopy.firmwareUpdateAvailableTitle,
                    versionText: notice.versionText,
                    noteText: interfaceLocale.identifier.hasPrefix("zh")
                        ? notice.noteTextZh
                        : notice.noteTextEn,
                    onUpdateNow: {
                        snoozedNoticeIdentity = notice.identity
                        onUpdate(notice.kind)
                    },
                    onRemindLater: { snoozedNoticeIdentity = notice.identity })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: Theme.Layout.sidebarWidth)
        .padding(.bottom, Self.bottomInset)
        .animation(.spring(response: 0.22, dampingFraction: 0.85), value: activeNotice?.identity)
    }
}
