import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI
import UniformTypeIdentifiers

struct ScreenSettingsSection: View {
    @ObservedObject var model: ScreenSettingsModel
    @State private var soundImportSlot: ScreenSoundSlot?
    @State private var isImportingSound = false
    /// Continuous value while dragging: slider rendering follows it by hand, and the quantized integer is committed only when crossing an integer boundary,
    /// to avoid rounding write-back and read-back, and a reconcile reply resetting the draft and making the thumb bounce.
    @State private var draggingBrightness: Double?

    /// Startup preset, re-read, and event cue sound upload are for troubleshooting and customization and are shown only in developer mode.
    var showsEngineering = true

    var body: some View {
        SVSettingsGroupLabel(AppCopy.deviceScreenSound).padding(.top, Theme.Spacing.md)
        SVSettingsCard {
            if model.snapshot.draft != nil {
                SVSettingsRow(title: L10n.AppDevice.deviceSettingsJoystickOrientation) {
                    SVSelect(values: orientationOptions, selection: orientationBinding).disabled(!model.canEdit)
                }
                SVSettingsRow(title: L10n.AppDevice.deviceBrightness) {
                    Text("\(model.snapshot.draft?.brightnessPercent ?? 0)%").foregroundStyle(Theme.Colors.textMuted).monospacedDigit()
                    Slider(value: brightnessBinding, in: 20...100) { editing in
                        if !editing { draggingBrightness = nil }
                    }
                        .frame(width: nightScaled(160)).tint(Theme.Colors.accentFill).disabled(!model.canEdit)
                }
                SVSettingsRow(title: L10n.AppDevice.deviceSettingsSoundEffects) {
                    SVSwitch(isOn: soundEffectsBinding, label: L10n.AppDevice.deviceSettingsSoundEffects, disabled: !model.canEdit)
                }
                SVSettingsRow(title: L10n.AppDevice.deviceSettingsStartupSound) {
                    SVSwitch(isOn: startupSoundBinding, label: L10n.AppDevice.deviceSettingsStartupSound, disabled: !model.canEdit)
                }
                if showsEngineering {
                    SVSettingsRow(title: L10n.AppDevice.deviceSettingsStartupPreset) {
                        SVSelect(values: [(ScreenStartupPreset.ps5, L10n.AppDevice.deviceSettingsPresetPS5),
                                          (ScreenStartupPreset.mac, L10n.AppDevice.deviceSettingsPresetMac)],
                                 selection: startupPresetBinding).disabled(!model.canEdit)
                    }
                }
            }
            // These settings count as saved only after the device confirms: changes stay here first, and pressing "Save" writes them to the device.
            SVSettingsRow(title: footerText, showsDivider: false) {
                if showsEngineering {
                    SVSmallButton(title: L10n.AppDevice.deviceSettingsReload, disabled: model.snapshot.phase == .saving) { model.reload() }
                }
                if model.snapshot.draft != nil {
                    SVButton(title: model.snapshot.phase == .saving ? L10n.AppDevice.deviceSettingsSaving : L10n.AppDevice.deviceSettingsSave,
                             size: .row, variant: .accent, isBusy: model.snapshot.phase == .saving,
                             disabled: !model.canEdit || !model.hasChanges) { model.save() }
                }
            }
            .foregroundStyle(footerColor)
        }

        if showsEngineering { engineering }
    }

    private var orientationOptions: [(ScreenJoystickOrientation, String)] {
        [(.normal, L10n.AppDevice.deviceSettingsOrientationNormal),
         (.rotateRight90, L10n.AppDevice.deviceSettingsOrientationRotateRight90),
         (.upsideDown, L10n.AppDevice.deviceSettingsOrientationUpsideDown),
         (.rotateLeft90, L10n.AppDevice.deviceSettingsOrientationRotateLeft90),
         (.mirrorHorizontal, L10n.AppDevice.deviceSettingsOrientationMirrorHorizontal),
         (.mirrorHorizontalRotateRight90, L10n.AppDevice.deviceSettingsOrientationMirrorHorizontalRotateRight90),
         (.mirrorHorizontalUpsideDown, L10n.AppDevice.deviceSettingsOrientationMirrorHorizontalUpsideDown),
         (.mirrorHorizontalRotateLeft90, L10n.AppDevice.deviceSettingsOrientationMirrorHorizontalRotateLeft90)]
    }

    /// When normal with no changes, no state is written (in developer mode the revision number is kept); with changes a hint says they are not yet written; when unreachable or failed, the reason is written.
    private var footerText: String {
        switch model.snapshot.phase {
        case .loaded:
            if model.hasChanges { return AppCopy.deviceUnsaved }
            return showsEngineering ? statusText : ""
        default: return statusText
        }
    }

    private var footerColor: Color {
        switch model.snapshot.phase {
        case .error, .outcomeUnknown: Theme.Colors.error
        default: Theme.Colors.textMuted
        }
    }

    @ViewBuilder private var engineering: some View {
        if model.supportsSoundAssets {
            SectionLabel(
                title: L10n.AppDevice.deviceSettingsSoundsSection,
                topSpacingAmount: 20,
                bottomSpacing: 12
            )
            VStack(spacing: Theme.Spacing.sm) {
                ForEach(ScreenSoundSlot.allCases, id: \.rawValue) { slot in
                    HStack(spacing: Theme.Spacing.md) {
                        Text(soundSlotTitle(slot))
                            .font(Typography.control())
                        Text(slot == .startup ? "≤ 5 s" : "≤ 3 s")
                            .font(Typography.micro(.medium))
                            .foregroundStyle(Theme.Colors.textMuted)
                        Spacer()
                        SVPageButton(title: L10n.AppDevice.deviceSettingsSoundsDefault) {
                            model.clearSoundAsset(slot: slot)
                        }
                        .disabled(model.snapshot.phase != .loaded || model.soundAssetBusySlot != nil)
                        SVButton(
                            title: model.soundAssetBusySlot == slot
                                ? L10n.AppDevice.deviceSettingsSoundsUploading
                                : L10n.AppDevice.deviceSettingsSoundsUpload,
                            size: .row, variant: .accent,
                            disabled: model.snapshot.phase != .loaded || model.soundAssetBusySlot != nil
                        ) {
                            soundImportSlot = slot
                            isImportingSound = true
                        }
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                }
                if model.soundAssetOperationFailed {
                    Text(L10n.AppDevice.deviceSettingsSoundsFailed)
                        .font(Typography.micro(.medium))
                        .foregroundStyle(Theme.Colors.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .fileImporter(
                isPresented: $isImportingSound,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: false
            ) { result in
                guard let slot = soundImportSlot,
                      case .success(let urls) = result,
                      let url = urls.first else { return }
                model.uploadSoundAsset(slot: slot, from: url)
            }
        }
    }

    private var statusText: String {
        switch model.snapshot.phase {
        case .reconnecting: L10n.AppDevice.deviceSettingsStatusReconnecting
        case .unsupported: L10n.AppDevice.deviceSettingsStatusUnsupported
        case .loaded: "\(L10n.AppDevice.deviceSettingsStatusRevision) \(model.snapshot.authoritative?.revision ?? 0)"
        case .saving: L10n.AppDevice.deviceSettingsStatusSaving
        case .error:
            switch model.snapshot.failure {
            case .response(status: .revisionConflict, detail: _):
                L10n.AppDevice.deviceSettingsStatusRevisionConflict
            case .response(status: .busy, detail: _):
                L10n.AppDevice.deviceSettingsStatusBusy
            case .response(status: .applyFailed, detail: _):
                L10n.AppDevice.deviceSettingsStatusApplyFailed
            default:
                L10n.AppDevice.deviceSettingsStatusError
            }
        case .outcomeUnknown:
            if case .response(status: .busy, detail: _) = model.snapshot.failure {
                L10n.AppDevice.deviceSettingsStatusBusyOutcomeUnknown
            } else {
                L10n.AppDevice.deviceSettingsStatusOutcomeUnknown
            }
        }
    }

    private var orientationBinding: Binding<ScreenJoystickOrientation> {
        Binding(
            get: { model.snapshot.draft?.joystickOrientation ?? .normal },
            set: { value in model.update { $0.joystickOrientation = value } }
        )
    }

    private var brightnessBinding: Binding<Double> {
        Binding(
            get: { draggingBrightness ?? Double(model.snapshot.draft?.brightnessPercent ?? 20) },
            set: { value in
                draggingBrightness = value
                let percent = Int(value.rounded())
                guard model.snapshot.draft?.brightnessPercent != UInt8(percent) else { return }
                model.update { $0.brightnessPercent = UInt8(percent) }
            }
        )
    }

    private var soundEffectsBinding: Binding<Bool> {
        Binding(
            get: { model.snapshot.draft?.soundEffectsEnabled ?? false },
            set: { value in model.update { $0.soundEffectsEnabled = value } }
        )
    }

    private var startupSoundBinding: Binding<Bool> {
        Binding(
            get: { model.snapshot.draft?.startupSoundEnabled ?? false },
            set: { value in model.update { $0.startupSoundEnabled = value } }
        )
    }

    private var startupPresetBinding: Binding<ScreenStartupPreset> {
        Binding(
            get: { model.snapshot.draft?.startupPreset ?? .ps5 },
            set: { value in model.update { $0.startupPreset = value } }
        )
    }

    private func soundSlotTitle(_ slot: ScreenSoundSlot) -> String {
        switch slot {
        case .startup: L10n.AppDevice.deviceSettingsSoundsStartup
        case .attention: L10n.AppDevice.deviceSettingsSoundsAttention
        case .ready: L10n.AppDevice.deviceSettingsSoundsReady
        case .error: L10n.AppDevice.deviceSettingsSoundsError
        }
    }
}
