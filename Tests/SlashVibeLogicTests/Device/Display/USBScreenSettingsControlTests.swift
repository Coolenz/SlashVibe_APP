import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

/// Body of `settings.screen.read` / `settings.screen.apply` on address 2.
/// Contract: firmware repo `docs/<refactor-docs-11.23>/<Mac-USB-integration-guide>.md`, "Address 2: link setup, version, battery and settings".
@Suite
struct USBScreenSettingsControlTests {
    @Test
    func argsKeepTheDeviceKeysAndOnlyTheMaskedFields() {
        #expect(USBScreenSettingsControl.args(for: command(kind: .getSnapshot)) == .object([:]))

        let all = USBScreenSettingsControl.args(for: command(
            kind: .applyPatch,
            fieldMask: .known,
            values: values(
                orientation: .mirrorHorizontalRotateRight90,
                brightness: 70,
                soundEffects: true,
                startupSound: true,
                preset: .mac
            )
        ))
        #expect(all == .object([
            "expected_revision": .number(4),
            "changes": .object([
                "brightness_percent": .number(70),
                "joystick_transform": .number(5),
                "sound_effects": .bool(true),
                "startup_sound_enabled": .bool(true),
                "startup_preset": .number(1),
            ]),
        ]))

        let subset = USBScreenSettingsControl.args(for: command(
            kind: .applyPatch,
            fieldMask: [.brightness],
            values: values(brightness: 42)
        ))
        #expect(subset == .object([
            "expected_revision": .number(4),
            "changes": .object(["brightness_percent": .number(42)]),
        ]))
    }

    @Test(arguments: [
        (ScreenJoystickOrientation.normal, Double(0)),
        (.rotateRight90, 1),
        (.upsideDown, 2),
        (.rotateLeft90, 3),
        (.mirrorHorizontal, 4),
        (.mirrorHorizontalRotateRight90, 5),
        (.mirrorHorizontalUpsideDown, 6),
        (.mirrorHorizontalRotateLeft90, 7),
    ])
    func joystickTransformsKeepTheDeviceCodes(
        orientation: ScreenJoystickOrientation,
        code: Double
    ) throws {
        let args = USBScreenSettingsControl.args(for: command(
            kind: .applyPatch,
            fieldMask: [.joystickOrientation],
            values: values(orientation: orientation)
        ))
        #expect(args == .object([
            "expected_revision": .number(4),
            "changes": .object(["joystick_transform": .number(code)]),
        ]))

        let response = try USBScreenSettingsControl.response(
            fields: settingsFields(transform: code),
            requestID: 1,
            kind: .snapshot
        )
        #expect(response.authoritativeSnapshot.values.joystickOrientation == orientation)
    }

    @Test(arguments: [
        (ScreenStartupPreset.ps5, Double(0)),
        (.mac, 1),
    ])
    func startupPresetsKeepTheDeviceCodes(
        preset: ScreenStartupPreset,
        code: Double
    ) throws {
        let args = USBScreenSettingsControl.args(for: command(
            kind: .applyPatch,
            fieldMask: [.startupPreset],
            values: values(preset: preset)
        ))
        #expect(args == .object([
            "expected_revision": .number(4),
            "changes": .object(["startup_preset": .number(code)]),
        ]))

        let response = try USBScreenSettingsControl.response(
            fields: settingsFields(preset: code),
            requestID: 1,
            kind: .snapshot
        )
        #expect(response.authoritativeSnapshot.values.startupPreset == preset)
    }

    @Test
    func aFullReplyDecodesIntoTheAuthoritativeSnapshot() throws {
        let response = try USBScreenSettingsControl.response(
            fields: settingsFields(),
            requestID: 9,
            kind: .patchResult
        )
        #expect(response.kind == .patchResult)
        #expect(response.status == .ok)
        #expect(response.requestID == 9)
        #expect(response.fieldMask == .known)
        #expect(response.detail == 0)
        #expect(response.authoritativeSnapshot.revision == 3)
        #expect(response.authoritativeSnapshot.values == values(
            orientation: .rotateLeft90,
            brightness: 60,
            soundEffects: true,
            startupSound: false,
            preset: .mac
        ))
    }

    @Test
    func repliesOutsideTheContractAreRejected() {
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: settingsFields(revision: -1),
                requestID: 1,
                kind: .snapshot
            )
        }
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: settingsFields(brightness: 19),
                requestID: 1,
                kind: .snapshot
            )
        }
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: settingsFields(brightness: 101),
                requestID: 1,
                kind: .snapshot
            )
        }
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: settingsFields(transform: 8),
                requestID: 1,
                kind: .snapshot
            )
        }
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: settingsFields(preset: 3),
                requestID: 1,
                kind: .snapshot
            )
        }
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: settingsFields(soundEffects: .number(1)),
                requestID: 1,
                kind: .snapshot
            )
        }
        #expect(throws: USBScreenSettingsControlError.malformed) {
            try USBScreenSettingsControl.response(
                fields: ["revision": .number(3)],
                requestID: 1,
                kind: .snapshot
            )
        }
    }

    @Test(arguments: [
        ("conflict", ScreenSettingsStatus.revisionConflict),
        ("busy", .busy),
        ("io_error", .applyFailed),
        ("outcome_unknown", .applyFailed),
        ("unavailable", .persistFailed),
        ("invalid_argument", .invalidRequest),
        ("unsupported_method", .unsupportedCommand),
        ("id_reused", .requestIDReused),
        ("expired_id", .requestIDReused),
        ("something_new", .invalidRequest),
    ])
    func deviceErrorCodesMapToSettingsStatuses(
        code: String,
        status: ScreenSettingsStatus
    ) {
        #expect(USBScreenSettingsControl.status(forDeviceCode: code) == status)
    }

    private func command(
        kind: ScreenSettingsCommandKind,
        fieldMask: ScreenSettingsFieldMask = [],
        values: ScreenSettingsValues? = nil
    ) -> ScreenSettingsCommand {
        ScreenSettingsCommand(
            kind: kind,
            requestID: 7,
            expectedRevision: 4,
            fieldMask: fieldMask,
            values: values ?? self.values()
        )
    }

    private func values(
        orientation: ScreenJoystickOrientation = .normal,
        brightness: UInt8 = 20,
        soundEffects: Bool = false,
        startupSound: Bool = false,
        preset: ScreenStartupPreset = .ps5
    ) -> ScreenSettingsValues {
        ScreenSettingsValues(
            joystickOrientation: orientation,
            brightnessPercent: brightness,
            soundEffectsEnabled: soundEffects,
            startupSoundEnabled: startupSound,
            startupPreset: preset
        )
    }

    private func settingsFields(
        revision: Double = 3,
        brightness: Double = 60,
        transform: Double = 3,
        soundEffects: PluginLinkJSON = .bool(true),
        startupSound: PluginLinkJSON = .bool(false),
        preset: Double = 1
    ) -> [String: PluginLinkJSON] {
        [
            "revision": .number(revision),
            "values": .object([
                "brightness_percent": .number(brightness),
                "joystick_transform": .number(transform),
                "sound_effects": soundEffects,
                "startup_sound_enabled": startupSound,
                "startup_preset": .number(preset),
            ]),
            "persistence": .string("stored"),
        ]
    }
}
