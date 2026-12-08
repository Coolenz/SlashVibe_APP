import Foundation

public enum USBScreenSettingsControlError: Error, Equatable, Sendable {
    /// The reply is a valid control message, but not what a settings method should return.
    case malformed
}

/// Screen settings methods on address 2: `settings.screen.read` reads the revision and current values,
/// `settings.screen.apply` submits changed items by revision.
/// Firmware: `components/sv_hostlink/src/control/runtime/ctl1_settings.c`.
public enum USBScreenSettingsControl {
    public static let read = USBControlMethod(target: .screen, name: "settings.screen.read")
    public static let apply = USBControlMethod(target: .screen, name: "settings.screen.apply")

    /// Request body. A read carries only an empty object; a write carries only the changed items within the mask, with the same key names as the `values` in the device's reply.
    public static func args(for command: ScreenSettingsCommand) -> PluginLinkJSON {
        guard command.kind == .applyPatch else { return .object([:]) }
        if let basisPoints = command.speakerVolumeBasisPoints {
            return .object([
                "expected_revision": .number(Double(command.expectedRevision)),
                "changes": .object(["speaker_volume_bps": .number(Double(basisPoints))]),
            ])
        }
        var changes: [String: PluginLinkJSON] = [:]
        if command.fieldMask.contains(.brightness) {
            changes["brightness_percent"] = .number(Double(command.values.brightnessPercent))
        }
        if command.fieldMask.contains(.joystickOrientation) {
            changes["joystick_transform"] = .number(Double(transformCode(command.values.joystickOrientation)))
        }
        if command.fieldMask.contains(.soundEffects) {
            changes["sound_effects"] = .bool(command.values.soundEffectsEnabled)
        }
        if command.fieldMask.contains(.startupSound) {
            changes["startup_sound_enabled"] = .bool(command.values.startupSoundEnabled)
        }
        if command.fieldMask.contains(.startupPreset) {
            changes["startup_preset"] = .number(Double(presetCode(command.values.startupPreset)))
        }
        return .object([
            "expected_revision": .number(Double(command.expectedRevision)),
            "changes": .object(changes),
        ])
    }

    /// The `ok` members of a successful reply. The device always returns the complete settings snapshot; a missing member or an out-of-range value is handled as an invalid reply.
    public static func response(
        fields: [String: PluginLinkJSON],
        requestID: UInt32,
        kind: ScreenSettingsResponseKind
    ) throws -> ScreenSettingsResponse {
        guard case .number(let revisionValue)? = fields["revision"],
              let revision = UInt32(exactly: revisionValue),
              case .object(let values)? = fields["values"],
              case .number(let brightnessValue)? = values["brightness_percent"],
              let brightness = UInt8(exactly: brightnessValue),
              (20...100).contains(brightness),
              case .number(let transformValue)? = values["joystick_transform"],
              let transform = UInt8(exactly: transformValue),
              let orientation = joystickOrientation(forTransform: transform),
              case .bool(let soundEffects)? = values["sound_effects"],
              case .bool(let startupSound)? = values["startup_sound_enabled"],
              case .number(let presetValue)? = values["startup_preset"],
              let preset = UInt8(exactly: presetValue),
              let startupPreset = startupPreset(forCode: preset) else {
            throw USBScreenSettingsControlError.malformed
        }
        let speakerVolume = try decodeSpeakerVolumeReading(values: values, fields: fields)
        return ScreenSettingsResponse(
            kind: kind,
            status: .ok,
            requestID: requestID,
            authoritativeSnapshot: ScreenSettingsSnapshot(
                revision: revision,
                values: ScreenSettingsValues(
                    joystickOrientation: orientation,
                    brightnessPercent: brightness,
                    soundEffectsEnabled: soundEffects,
                    startupSoundEnabled: startupSound,
                    startupPreset: startupPreset
                ),
                speakerVolume: speakerVolume
            ),
            fieldMask: .known,
            detail: 0
        )
    }

    /// Device error code to settings status. Unregistered codes are handled as request errors.
    /// The firmware's `conflict` carries only the current revision; the caller obtains the full snapshot by issuing another read.
    public static func status(forDeviceCode code: String) -> ScreenSettingsStatus {
        switch code {
        case "conflict":
            .revisionConflict
        case "busy":
            .busy
        case "io_error", "outcome_unknown":
            .applyFailed
        case "unavailable":
            .persistFailed
        case "unsupported_target", "unsupported_method":
            .unsupportedCommand
        case "id_reused", "expired_id":
            .requestIDReused
        default:
            .invalidRequest
        }
    }

    private static func decodeSpeakerVolumeReading(
        values: [String: PluginLinkJSON], fields: [String: PluginLinkJSON]
    ) throws -> ScreenSpeakerVolumeReading? {
        let basisPointsValue = values["speaker_volume_bps"]
        let stateValue = values["speaker_volume_state"]
        if basisPointsValue == nil && stateValue == nil { return nil }
        guard case .number(let rawBasisPoints)? = basisPointsValue,
              let basisPoints = UInt16(exactly: rawBasisPoints),
              basisPoints <= ScreenSpeakerVolumeReading.maximumBasisPoints,
              case .string(let rawState)? = stateValue,
              let state = ScreenSpeakerVolumeReading.State(rawValue: rawState),
              case .string(let rawPersistence)? = fields["persistence"],
              let persistence = ScreenSpeakerVolumeReading.Persistence(rawValue: rawPersistence) else {
            throw USBScreenSettingsControlError.malformed
        }
        return ScreenSpeakerVolumeReading(basisPoints: basisPoints, state: state, persistence: persistence)
    }

    private static func transformCode(_ orientation: ScreenJoystickOrientation) -> UInt8 {
        switch orientation {
        case .normal: 0
        case .rotateRight90: 1
        case .upsideDown: 2
        case .rotateLeft90: 3
        case .mirrorHorizontal: 4
        case .mirrorHorizontalRotateRight90: 5
        case .mirrorHorizontalUpsideDown: 6
        case .mirrorHorizontalRotateLeft90: 7
        }
    }

    private static func joystickOrientation(
        forTransform code: UInt8
    ) -> ScreenJoystickOrientation? {
        switch code {
        case 0: .normal
        case 1: .rotateRight90
        case 2: .upsideDown
        case 3: .rotateLeft90
        case 4: .mirrorHorizontal
        case 5: .mirrorHorizontalRotateRight90
        case 6: .mirrorHorizontalUpsideDown
        case 7: .mirrorHorizontalRotateLeft90
        default: nil
        }
    }

    private static func presetCode(_ preset: ScreenStartupPreset) -> UInt8 {
        switch preset {
        case .ps5: 0
        case .mac: 1
        }
    }

    private static func startupPreset(forCode code: UInt8) -> ScreenStartupPreset? {
        switch code {
        case 0, 2: .ps5
        case 1: .mac
        default: nil
        }
    }
}
