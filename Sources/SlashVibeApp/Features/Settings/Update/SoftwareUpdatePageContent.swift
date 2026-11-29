import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Software update dialog: the same visual language as the firmware update page (version section + status row + single progress bar + button group).
/// Installation completes and then waits for a restart to take effect (staged update, restart is the commit point), and supports manually dragging to a downgrade branch.
struct SoftwareUpdatePageContent: View {
    @Environment(\.locale) private var locale
    @ObservedObject var model: SoftwareUpdateModel
    let relaunch: () -> Void
    let onBack: () -> Void

    private var uiState: SoftwareUpdateModel.UIState { model.uiState }
    private var snapshot: SoftwareUpdateSnapshot { uiState.snapshot }
    private var isBusy: Bool { uiState.isBusy }

    private enum PagePhase: Equatable {
        case checking, upToDate, available, downloading, readyToInstall, installing
        case installed, manualDrag, failed
    }
    private var phase: PagePhase {
        if let failure = snapshot.failure, !isBusy, snapshot.phase != .installed {
            _ = failure
            return .failed
        }
        switch snapshot.phase {
        case .idle: return snapshot.available != nil ? .available : .upToDate
        case .checking: return .checking
        case .upToDate: return .upToDate
        case .available: return .available
        case .downloading: return .downloading
        case .readyToInstall: return .readyToInstall
        case .installing: return .installing
        case .installed:
            return snapshot.manualDragAppURL != nil ? .manualDrag : .installed
        }
    }

    var body: some View {
        let _ = locale
        SVDialog(title: CreatorCopy.softwareUpdateSection, width: .points(520),
            height: releaseNotes == nil ? 388 : 520, onClose: onBack) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                versionSummary
                Rectangle().fill(Theme.Colors.ruleSoft).frame(height: 1)
                if let releaseNotes {
                    releaseNotesBlock(releaseNotes)
                }
                statusArea
            }
        } footer: {
            HStack(spacing: Theme.Spacing.md) {
                Spacer(minLength: 0)
                actions
            }.frame(height: 36)
        }
        .task {
            await model.start()
        }
    }

    /// Update highlights are shown only while an available update is still mounted (available is non-empty), in the UI locale's language.
    private var releaseNotes: String? {
        guard let entry = snapshot.available else { return nil }
        let notes = locale.identifier.hasPrefix("zh") ? entry.notesZh : entry.notesEn
        return notes.isEmpty ? nil : notes
    }

    private func releaseNotesBlock(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(CreatorCopy.softwareUpdateNotes)
                .font(Typography.micro())
                .foregroundStyle(Theme.Colors.textMuted)
            Text(notes)
                .font(Typography.control())
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        }.frame(height: 112, alignment: .topLeading)
    }

    private var versionSummary: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.xxl) {
            versionColumn(CreatorCopy.softwareCurrentVersion,
                value: snapshot.currentVersion.isEmpty ? nil : snapshot.currentVersion)
            versionColumn(CreatorCopy.softwareNewVersion,
                value: snapshot.available?.version,
                accent: snapshot.available != nil)
        }.frame(minHeight: 64, alignment: .topLeading)
    }
    private func versionColumn(_ label: String, value: String?, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(label).font(Typography.micro())
                .foregroundStyle(Theme.Colors.textMuted)
            Text(value.flatMap { $0.isEmpty ? nil : $0 } ?? CreatorCopy.notRetrieved)
                .font(Typography.sectionTitle())
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(accent ? Theme.Colors.logoAccent : Theme.Colors.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progress: Double? {
        guard phase == .downloading, snapshot.totalBytes > 0 else { return nil }
        return min(1, Double(snapshot.downloadedBytes) / Double(snapshot.totalBytes))
    }

    private var statusArea: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                if isBusy || phase == .checking {
                    ProgressView().controlSize(.small)
                } else if phase == .upToDate || phase == .installed {
                    Image(systemName: "checkmark").foregroundStyle(Theme.Colors.logoAccent)
                }
                Text(statusTitle).font(Typography.body(.medium))
                Spacer(minLength: 8)
                if let progress {
                    Text("\(Int(progress * 100))%").monospacedDigit()
                        .font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            if let progress {
                ProgressView(value: progress).tint(Theme.Colors.logoAccent)
            }
            Text(statusHint).font(Typography.control())
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let description = failureDescription {
                TechnicalDetailDisclosure(detail: description)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 123, alignment: .top)
    }
    private var failureDescription: String? {
        if phase == .failed { return snapshot.failure?.description }
        return nil
    }

    private var statusTitle: String {
        switch phase {
        case .checking: CreatorCopy.softwareChecking
        case .upToDate: CreatorCopy.softwareUpToDateTitle
        case .available: CreatorCopy.softwareAvailableTitle
        case .downloading: CreatorCopy.softwareDownloading
        case .readyToInstall: CreatorCopy.softwareReadyToInstall
        case .installing: CreatorCopy.softwareInstalling
        case .installed: CreatorCopy.softwareInstalled
        case .manualDrag: CreatorCopy.softwareManualDrag
        case .failed: CreatorCopy.softwareUpdateFailed
        }
    }
    private var statusHint: String {
        switch phase {
        case .checking: CreatorCopy.softwareCheckingHint
        case .upToDate: CreatorCopy.softwareUpToDateHint
        case .available: CreatorCopy.softwareAvailableHint
        case .downloading: CreatorCopy.softwareDownloadingHint
        case .readyToInstall: CreatorCopy.softwareReadyToInstallHint
        case .installing: CreatorCopy.softwareInstallingHint
        case .installed: CreatorCopy.softwareInstalledHint
        case .manualDrag: CreatorCopy.softwareManualDragHint
        case .failed: snapshot.failure?.isRetryable == true
            ? CreatorCopy.softwareRetryHint : CreatorCopy.softwareFailedNoRetryHint
        }
    }

    private func perform(_ action: SoftwareUpdateAction) {
        model.perform(action)
    }

    @ViewBuilder private var actions: some View {
        switch phase {
        case .available:
            SVPageButton(title: CreatorCopy.cancel, action: onBack)
            SVPageButton(title: CreatorCopy.softwareDownloadUpdate, primary: true, disabled: !uiState.canDownload) {
                perform(.download)
            }
        case .downloading, .checking, .installing:
            EmptyView()
        case .readyToInstall:
            SVPageButton(title: CreatorCopy.close, action: onBack)
            SVPageButton(title: CreatorCopy.softwareInstallUpdate, primary: true, disabled: !uiState.canInstall) {
                perform(.install)
            }
        case .installed:
            SVPageButton(title: CreatorCopy.close, action: onBack)
            SVPageButton(title: CreatorCopy.softwareRelaunch, primary: true, action: relaunch)
        case .manualDrag:
            SVPageButton(title: CreatorCopy.close, action: onBack)
            SVPageButton(title: CreatorCopy.softwareRevealInFinder, primary: true) {
                model.revealManualDragInFinder()
            }
        case .failed:
            SVPageButton(title: CreatorCopy.close, action: onBack)
            if snapshot.failure?.isRetryable == true {
                SVPageButton(title: CreatorCopy.softwareCheck, primary: true, disabled: !uiState.canCheck) {
                    perform(.check)
                }
            }
        case .upToDate:
            SVPageButton(title: CreatorCopy.softwareCheck, disabled: !uiState.canCheck) { perform(.check) }
            SVPageButton(title: CreatorCopy.close, primary: true, action: onBack)
        }
    }
}
