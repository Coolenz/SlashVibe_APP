import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// A last-received UI observation, never a substitute for live readiness.
struct DeviceFirmwareReadout: Equatable {
    var info: ScreenDeviceInfo?
    var receivedAt: Date?
    var isConnected = false
    mutating func receive(_ connection: ScreenConnectionState, isFirmwarePresented: Bool) {
        guard !isFirmwarePresented else { return }
        isConnected = connection.phase == .ready
        if connection.deviceInfo != info { receive(connection.deviceInfo, at: connection.updatedAt) }
    }
    mutating func receive(_ value: ScreenDeviceInfo?, at date: Date = Date()) {
        guard let value else { return }
        info = value
        receivedAt = date
    }
}

/// One stable dialog for the whole remote firmware update: adjudication, staging
/// download and installation share a single progress bar (staging 0–0.5, install 0.5–1).
struct FirmwarePageContent: View {
    @Environment(\.locale) private var locale
    @ObservedObject var model: ScreenFirmwareUpdateModel
    @ObservedObject var device: DisplayCoordinator
    let onBack: () -> Void
    /// Jump for the requiresAppUpdate phase: close this page and switch the Settings page to the software section.
    var onUpdateApp: (() -> Void)? = nil
    @State private var installRequested = false
    @State private var deviceReadout = DeviceFirmwareReadout()
    @State private var failureRecordedAt = Date()
    @State private var diagnosticsCopied = false
    @State private var previousPhase: FirmwareUpdatePresentationPhase?

    private var uiState: ScreenFirmwareUpdateUIState { model.uiState }
    /// The loopback endpoint is a simulated device: it has no firmware to update, so it is treated as not connected.
    private var connected: Bool {
        device.connectionState.phase == .ready
            && !device.connectionState.isLoopback
    }
    /// Screen offline is backstopped by HostLink's live state: if the screen is unplugged after a check, the verdict presentation immediately yields to the whole-page not-connected state.
    private var phase: FirmwareUpdatePresentationPhase {
        if !uiState.isHydrated { return .checking }
        var resolved = uiState.phase
        if !connected, resolved == .available || resolved == .upToDate { resolved = .deviceNotConnected }
        return resolved
    }
    private var canInstall: Bool {
        connected && uiState.canInstall && !installRequested
    }
    private var isBusy: Bool { uiState.isBusy }

    var body: some View {
        let _ = locale
        SVDialog(title: CreatorCopy.firmware, width: .points(520),
                   height: diagnostics == nil ? 396 : 488, onClose: onBack) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                versionSummary
                Rectangle().fill(Theme.Colors.ruleSoft).frame(height: 1)
                statusArea
            }
        } footer: {
            HStack(spacing: Theme.Spacing.md) {
                Spacer(minLength: 0)
                actions
            }.frame(height: 36)
        }
        .onAppear { deviceReadout.receive(device.connectionState, isFirmwarePresented: false) }
        .task { await model.start() }
        .onChange(of: device.connectionState) { connection in
            if deviceReadout.info == nil || !uiState.snapshot.isWorking {
                deviceReadout.receive(connection, isFirmwarePresented: false)
            }
        }
        .onChange(of: uiState) { _ in
            installRequested = false
            let current = phase
            if current == .failed, previousPhase != .failed { failureRecordedAt = Date() }
            previousPhase = current
        }
    }

    // MARK: - Version section: three-end connection snapshot (current: not connected / version unknown / version number) + arrears target version (new)

    private struct FirmwareVersionColumn: Equatable {
        let label: String
        let current: String
        let target: String?
    }
    private var versionColumns: [FirmwareVersionColumn] {
        let probes = uiState.remote.probes
        let plan = uiState.remote.plan
        return [
            FirmwareVersionColumn(label: CreatorCopy.firmwareTargetScreen,
                                  current: readoutText(.p4, probes: probes), target: plan?.p4?.version.text),
            FirmwareVersionColumn(label: CreatorCopy.firmwareTargetController,
                                  current: readoutText(.tx, probes: probes), target: plan?.tx?.version.text),
            FirmwareVersionColumn(label: CreatorCopy.firmwareTargetReceiver,
                                  current: readoutText(.rx, probes: probes), target: plan?.rx?.version.text),
        ]
    }
    private func readoutText(_ target: DeviceFirmwareTarget, probes: DeviceFirmwareProbes?) -> String {
        switch DeviceFirmwarePresentation.readout(target, probes: probes) {
        case .notProbed: CreatorCopy.notRetrieved
        case .notConnected: CreatorCopy.firmwareTargetNotConnected
        case .versionUnknown: CreatorCopy.firmwareVersionUnknown
        case .version(let text): text
        }
    }
    private var versionSummary: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.md) {
                Text(CreatorCopy.firmwareCurrentLabel)
                    .font(Typography.micro())
                    .foregroundStyle(Theme.Colors.textMuted)
                if uiState.remote.plan != nil {
                    Text(CreatorCopy.firmwareNewVersionLabel)
                        .font(Typography.micro())
                        .foregroundStyle(Theme.Colors.textMuted)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .top, spacing: Theme.Spacing.xxl) {
                ForEach(versionColumns, id: \.label) { column in
                    versionColumn(column)
                }
            }
        }
        .frame(minHeight: 64, alignment: .topLeading)
    }
    private func versionColumn(_ column: FirmwareVersionColumn) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(column.label)
                .font(Typography.caption(.medium))
                .foregroundStyle(Theme.Colors.textSecondary)
            Text(column.current)
                .font(Typography.sectionTitle())
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(Theme.Colors.textPrimary)
            if let target = column.target {
                Text("→ \(target)")
                    .font(Typography.sectionTitle())
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(Theme.Colors.logoAccent)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Status section

    private var statusArea: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else if phase == .succeeded || phase == .upToDate {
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
            if diagnostics == nil {
                Text(statusHint).font(Typography.control())
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if let diagnostics {
                Text(failureConclusion(diagnostics.kind))
                    .font(Typography.control())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                diagnosticsBlock(diagnostics)
            } else if let description = failureDescription, description != uiState.remote.screenReleaseIssue {
                // The raw text of download and write failures is for developers: the conclusion is already in the title and hint, so the raw text goes into technical details;
                // the others (recording in progress, another update in progress, and other mutual-exclusion conflicts) are already plain language and are shown as usual.
                if isFailurePhase {
                    TechnicalDetailDisclosure(detail: description)
                } else {
                    Text(description).font(Typography.caption())
                        .foregroundStyle(Theme.Colors.error)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            } else if let issue = uiState.remote.screenReleaseIssue, !isBusy {
                Text(CreatorCopy.firmwareScreenReleaseIssue).font(Typography.caption())
                    .foregroundStyle(Theme.Colors.error)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                TechnicalDetailDisclosure(detail: issue)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 123, alignment: .top)
    }

    /// Diagnostic data of the failure page: generated only in the failure phase, with the conclusion and the facts presented separately.
    private var diagnostics: FirmwareFailureDiagnostics? {
        guard phase == .failed else { return nil }
        return FirmwareFailureDiagnosticsBuilder.make(
            workflow: uiState.snapshot,
            appVersion: FirmwareDiagnosticsHost.appVersion,
            channel: FirmwareDiagnosticsHost.channel,
            macOSVersion: FirmwareDiagnosticsHost.macOSVersion,
            now: failureRecordedAt)
    }

    private func failureConclusion(_ kind: FirmwareFailureDiagnostics.Kind) -> String {
        switch kind {
        case .rejected: CreatorCopy.firmwareFailureRejected
        case .disconnected: CreatorCopy.firmwareFailureDisconnected
        case .incomplete: CreatorCopy.firmwareFailureIncomplete
        }
    }

    private func diagnosticsBlock(_ report: FirmwareFailureDiagnostics) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ForEach(report.fields, id: \.key) { field in
                HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                    Text(field.key)
                        .frame(width: 62, alignment: .leading)
                        .foregroundStyle(Theme.Colors.textMuted)
                    Text(field.value)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(Typography.mono())
                .foregroundStyle(Theme.Colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.sm)
        .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private func copyDiagnostics(_ report: FirmwareFailureDiagnostics) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.copyText, forType: .string)
        diagnosticsCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            diagnosticsCopied = false
        }
    }
    private var isFailurePhase: Bool {
        if case .stagingFailed = phase { return true }
        return phase == .failed
    }

    private var failureDescription: String? {
        if case .stagingFailed(let description, _) = phase { return description }
        if phase == .failed { return uiState.actionErrorMessage ?? uiState.snapshot.failure?.description }
        // A pending handoff is not a failure: the "waiting for restart" error thrown by the action is carried by the status section hint and does not appear as red text.
        if phase == .pendingRestart { return nil }
        if !uiState.isBusy { return uiState.actionErrorMessage }
        return nil
    }
    private var progress: Double? {
        DeviceFirmwarePresentation.progress(remote: uiState.remote, workflow: uiState.snapshot, phase: phase)
    }
    private var statusTitle: String {
        switch phase {
        case .notChecked: CreatorCopy.firmwareNotCheckedTitle
        case .checking: CreatorCopy.firmwareChecking
        case .deviceNotConnected: CreatorCopy.firmwareGateTitle
        case .unavailable: CreatorCopy.firmwareOnlineUnavailable
        case .upToDate: CreatorCopy.firmwareLatest
        case .requiresAppUpdate: CreatorCopy.firmwareRequiresAppUpdate
        case .available: CreatorCopy.firmwareUpdateAvailableTitle
        case .staging: CreatorCopy.firmwareStaging
        case .stagingFailed: CreatorCopy.firmwareDownloadFailed
        case .preparing: CreatorCopy.firmwarePreparing
        case .waitingForController: CreatorCopy.firmwareWaiting
        case .installing: CreatorCopy.firmwareTransfer
        case .verifying: CreatorCopy.firmwareVerify
        case .succeeded: CreatorCopy.firmwareSuccess
        case .pendingRestart: CreatorCopy.firmwarePendingRestart
        case .failed: CreatorCopy.firmwareUpdateFailed
        }
    }
    private var statusHint: String {
        switch phase {
        case .notChecked:
            uiState.voiceDeferred ? CreatorCopy.firmwareVoiceDeferredHint : CreatorCopy.firmwareNotCheckedHint
        case .checking: CreatorCopy.firmwareCheckingHint
        case .deviceNotConnected: CreatorCopy.firmwareGateHint
        case .unavailable: CreatorCopy.firmwareOnlineUnavailableHint
        case .upToDate: CreatorCopy.firmwareLatestHint
        case .requiresAppUpdate: CreatorCopy.firmwareRequiresAppUpdateHint
        case .available: CreatorCopy.firmwareOneClickHint
        case .staging: CreatorCopy.firmwareDownloadWait
        case .stagingFailed: CreatorCopy.firmwareRetryHint
        case .preparing: CreatorCopy.firmwarePreparingHint
        case .waitingForController: CreatorCopy.firmwareWaitingHint
        case .installing: CreatorCopy.firmwareTransferHint
        case .verifying: CreatorCopy.firmwareVerifyHint
        case .succeeded: CreatorCopy.firmwareSuccessHint
        case .pendingRestart: CreatorCopy.firmwarePendingRestartHint
        case .failed: CreatorCopy.firmwareRetryHint
        }
    }

    // MARK: - Buttons

    @ViewBuilder private var actions: some View {
        if phase == .available {
            SVPageButton(title: CreatorCopy.cancel, action: onBack)
            if !canInstall, uiState.remote.screenReleaseIssue != nil {
                SVPageButton(title: CreatorCopy.firmwareRefresh, primary: true, disabled: isBusy) { perform(.refresh) }
            } else {
                SVPageButton(title: CreatorCopy.firmwareUpdateNow, primary: true, disabled: !canInstall) {
                    guard canInstall else { return }
                    installRequested = true
                    perform(.install)
                }
            }
        } else if case .stagingFailed(_, let retryable) = phase {
            SVPageButton(title: CreatorCopy.close, action: onBack)
            if retryable {
                SVPageButton(title: CreatorCopy.firmwareRetryDownload, primary: true, disabled: !canInstall) {
                    guard canInstall else { return }
                    installRequested = true
                    perform(.install)
                }
            } else {
                SVPageButton(title: CreatorCopy.firmwareRefresh, primary: true, disabled: isBusy) { perform(.refresh) }
            }
        } else if case .requiresAppUpdate = phase {
            SVPageButton(title: CreatorCopy.close, action: onBack)
            SVPageButton(title: CreatorCopy.firmwareGoAppUpdate, primary: true) { onUpdateApp?() }
        } else if phase == .waitingForController {
            SVPageButton(title: CreatorCopy.cancel) { perform(.cancelWaiting) }
        } else if phase == .succeeded {
            SVPageButton(title: CreatorCopy.close, action: onBack)
        } else if phase == .pendingRestart {
            SVPageButton(title: CreatorCopy.close, action: onBack)
            SVPageButton(title: CreatorCopy.firmwareRefresh, primary: true, disabled: isBusy || !connected) {
                perform(.refresh)
            }
        } else if phase == .failed {
            SVPageButton(title: CreatorCopy.close, action: onBack)
            if let diagnostics {
                SVPageButton(title: diagnosticsCopied ? CreatorCopy.firmwareCopied : CreatorCopy.firmwareCopyDiagnostics) {
                    copyDiagnostics(diagnostics)
                }
                if diagnostics.kind.allowsRetry {
                    SVPageButton(title: CreatorCopy.firmwareRetry, primary: true, disabled: isBusy || !connected) {
                        perform(.refresh)
                    }
                }
            } else {
                SVPageButton(title: CreatorCopy.firmwareRefresh, primary: true, disabled: isBusy || !connected) { perform(.refresh) }
            }
        } else if !isBusy {
            // Re-check is allowed after the whole page is not connected / already up to date: the previous conclusion represents only the connection snapshot at that time (including TX/RX absence),
            // so no need to close the dialog after reconnecting or swapping modules.
            SVPageButton(title: CreatorCopy.firmwareRefresh, disabled: !connected || isBusy) { perform(.refresh) }
            SVPageButton(title: CreatorCopy.close, primary: true, action: onBack)
        }
    }
    private func perform(_ action: ScreenFirmwareUpdateAction) {
        model.perform(action)
    }
}
