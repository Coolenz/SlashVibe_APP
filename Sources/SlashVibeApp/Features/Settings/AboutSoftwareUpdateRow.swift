import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// Software update summary row in the About section: in the latest state it triggers a check directly here; with an update or failure details, it expands into the update dialog.
struct AboutSoftwareUpdateRow: View {
    @ObservedObject var badge: UpdateBadgeStore
    let onCheck: () -> Void
    let onViewUpdate: () -> Void

    var body: some View {
        SVSettingsRow(title: AppCopy.aboutUpdates, hint: statusText, hintBelow: true, showsDivider: false) { actions }
    }

    private var hasUpdate: Bool {
        switch badge.softwareSummary.phase {
        case .available, .downloading, .readyToInstall, .installing, .installed: true
        default: false
        }
    }

    private var statusText: String {
        let summary = badge.softwareSummary
        if summary.phase == .checking { return CreatorCopy.softwareCheckingTitle }
        if hasUpdate {
            return summary.availableVersionText.isEmpty
                ? CreatorCopy.softwareAvailableTitle
                : CreatorCopy.softwareUpdateToVersion(summary.availableVersionText)
        }
        if summary.failureIsRetryable != nil { return CreatorCopy.softwareUpdateFailed }
        return CreatorCopy.softwareUpToDateTitle
    }

    @ViewBuilder private var actions: some View {
        if badge.softwareSummary.phase == .checking {
            EmptyView()
        } else if hasUpdate {
            SVSmallButton(title: CreatorCopy.softwareViewUpdate, kind: .accent, action: onViewUpdate)
        } else if badge.softwareSummary.failureIsRetryable == false {
            SVSmallButton(title: CreatorCopy.softwareViewUpdate, action: onViewUpdate)
        } else {
            SVSmallButton(title: CreatorCopy.softwareCheck, action: onCheck)
        }
    }
}
