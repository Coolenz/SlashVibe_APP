import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI
import UniformTypeIdentifiers

struct WirelessHallCalibrationSection: View {
    @ObservedObject var model: WirelessHallCalibrationModel
    @State private var confirming = false
    @State private var rangeInput = ""
    @State private var exportDocument: HallCaptureDocument?
    @State private var isExporting = false
    @FocusState private var focusedField: String?
    var body: some View {
        SectionLabel(title: L10n.AppDevice.hallTitle, topSpacingAmount: 24, bottomSpacing: 16)
        ConfigCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Text(L10n.AppDevice.hallHint)
                    .font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(statusText).font(Typography.body(.medium)).foregroundStyle(Theme.Colors.textPrimary)
                if model.uiState.snapshot.isWorking { ProgressView().controlSize(.small) }
                if let failure = model.uiState.actionError ?? model.uiState.snapshot.failure {
                    Text(WirelessHallCalibrationModel.errorText(failure))
                        .font(Typography.caption()).foregroundStyle(Theme.Colors.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.vertical, SettingsChrome.rowVerticalPadding)
            SettingsDivider()
            remoteControls
            SettingsDivider()
            HStack(spacing: Theme.Spacing.md) {
                SVPageButton(title: L10n.AppDevice.hallQuery) { model.perform(.query) }
                    .disabled(!model.uiState.canStart)
                SVPageButton(title: L10n.AppDevice.hallStart, systemImage: "dot.radiowaves.left.and.right", primary: true, disabled: !model.uiState.canStart || (!rangeInput.isEmpty && parsedRange == nil)) {
                    confirming = true
                }
                SVPageButton(title: L10n.AppDevice.hallCancel) { model.perform(.cancel) }
                    .disabled(!model.uiState.canCancel)
            }.padding(.vertical, SettingsChrome.rowVerticalPadding)
        }
        .task { await model.observe() }
        .onDisappear { if model.uiState.snapshot.capture?.active == true { model.stopCapture() } }
        .fileExporter(isPresented: $isExporting,
                      document: exportDocument,
                      contentType: UTType.json,
                      defaultFilename: "hall-capture.jsonl",
                      onCompletion: { result in
                          if case .failure(let error) = result { model.reportExportFailure(error) }
                      })
        .overlay {
            if confirming {
                SVConfirmDialog(title: L10n.AppDevice.hallStart, message: L10n.AppDevice.hallHint,
                                confirm: L10n.AppDevice.hallStart,
                                onCancel: { confirming = false },
                                onConfirm: {
                                    confirming = false
                                    if let range = parsedRange { model.perform(.startRange(range)) }
                                    else { model.perform(.start) }
                                })
            }
        }
    }
    private var parsedRange: UInt16? {
        guard !rangeInput.isEmpty, rangeInput.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt16(rangeInput), value <= 3290 else { return nil }
        return value
    }
    private var remoteControls: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text(L10n.AppDevice.hallControls).font(Typography.body(.medium))
            FormField(label: L10n.AppDevice.hallRange, text: $rangeInput, field: "range", focus: $focusedField)
            SVPageButton(title: L10n.AppDevice.hallSetRange) {
                if let range = parsedRange { model.perform(.setRange(range)) }
            }.disabled(!model.uiState.canStart || parsedRange == nil || parsedRange == 0)
            let remote = model.uiState.snapshot.observation?.remote
            Toggle(isOn: Binding(get: { remote?.ledEnabled ?? false }, set: { model.perform(.led($0)) })) {
                HStack { Text(L10n.AppDevice.hallLed); if remote == nil { Text("—") } }
            }.disabled(!model.uiState.canStart || remote == nil)
            Toggle(isOn: Binding(get: { remote?.streamEnabled ?? false }, set: { model.perform(.stream($0)) })) {
                HStack { Text(L10n.AppDevice.hallStream); if remote == nil { Text("—") } }
            }.disabled(!model.uiState.canStart || remote == nil)
            if let reading = remote {
                Text("ADC: \(reading.measurementValid ? String(reading.rawADC) : "—") · physical: \(reading.measurementValid ? String(reading.physicalMV) : "—") mV · normalized: \(reading.measurementValid ? String(reading.normalizedMV) : "—") mV")
                    .font(Typography.caption()).textSelection(.enabled)
                Text("B: \(reading.flags & WirelessHallRemoteReading.Flags.baselineValidMask != 0 ? String(reading.baselineMV) : "—") mV · d: \(reading.deviationMV.map(String.init) ?? "—") mV · R: \(reading.rangeMV) mV · [\(reading.lowerMV.map(String.init) ?? "—"), \(reading.upperMV.map(String.init) ?? "—")] mV")
                    .font(Typography.caption()).textSelection(.enabled)
            }
            Text(L10n.AppDevice.hallRemoteHint).font(Typography.caption()).foregroundStyle(Theme.Colors.textSecondary)
            HStack {
                SVPageButton(title: L10n.AppDevice.hallCapture) { model.capture() }.disabled(!model.uiState.canStart)
                SVPageButton(title: L10n.AppDevice.hallCaptureStop) { model.stopCapture() }
                    .disabled(model.uiState.snapshot.capture?.active != true)
            }
            if let capture = model.uiState.snapshot.capture {
                Picker(L10n.AppDevice.hallCondition, selection: Binding(get: { capture.condition }, set: { model.mark($0) })) {
                    ForEach(WirelessHallCondition.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.disabled(!capture.active)
                Text(capture.streamInterrupted ? L10n.AppDevice.hallInterrupted : capture.stale ? L10n.AppDevice.hallStale : L10n.AppDevice.hallLive).font(Typography.caption())
                Text(capture.restorationConfirmed ? L10n.AppDevice.hallRestored : L10n.AppDevice.hallRestorePending).font(Typography.caption())
                SVPageButton(title: L10n.AppDevice.hallExport) {
                    if let data = model.exportCaptureData() {
                        exportDocument = HallCaptureDocument(data: data)
                        isExporting = true
                    }
                }.disabled(capture.records.isEmpty)
            }
        }.padding(.vertical, SettingsChrome.rowVerticalPadding)
    }
    private var statusText: String {
        switch model.uiState.snapshot.phase {
        case .idle:
            if let observation = model.uiState.snapshot.observation {
                if observation.result == .cancelled { L10n.AppDevice.hallCancelled }
                else if observation.result != .ok { WirelessHallCalibrationModel.errorText(.deviceRejected(observation.result)) }
                else if observation.state == .disabled { L10n.AppDevice.hallUnsupported }
                else if observation.isActive { L10n.AppDevice.hallActive }
                else { L10n.AppDevice.hallQueryDone }
            } else { L10n.AppDevice.hallUnchecked }
        case .checking, .preparing: L10n.AppDevice.hallChecking
        case .running: model.uiState.snapshot.capture?.active == true ? L10n.AppDevice.hallLive : L10n.AppDevice.hallRunning
        case .cancelling: L10n.AppDevice.hallCancelling
        case .succeeded: L10n.AppDevice.hallSucceeded
        case .settingsSaved: L10n.AppDevice.hallSettingsSaved
        case .cancelled: L10n.AppDevice.hallCancelled
        case .failed: L10n.AppDevice.initializationFailed
        case .outcomeUnknown: L10n.AppDevice.hallUnknown
        }
    }
}
