import Foundation

/// Which microphone a dictation captures from: the user's setting under Settings › Voice › Input source
/// (docs/adr/0013-dictation-microphone-policy.md). The device microphone is the one of the device endpoint in use
/// (ADR 0008 "Mutually exclusive device endpoints, real device first"); the Mac microphone is the Mac's default input, or the
/// input device chosen under developer mode.
public enum DictationMicrophonePolicy: String, Sendable, Codable, CaseIterable {
    /// Follows where the key was pressed: a key on the device uses the device microphone, a shortcut or button on the Mac
    /// uses the Mac microphone.
    case automatic = "__auto__"
    /// The device microphone for every trigger. For a Mac trigger whose device capture cannot start, the Mac microphone is
    /// used instead and the user is told.
    case preferDevice = "__prefer_device__"
    /// The Mac microphone for every trigger, a key on the device included.
    case systemOnly = "__system__"

    /// Whether a shortcut or button on the Mac captures from the device microphone when the device is available.
    public var usesDeviceMicrophoneForMacTriggers: Bool { self == .preferDevice }

    /// Whether a key on the device captures from the device microphone. Only an explicit "Mac microphone only" overrides
    /// the device the user is holding: what is said into the device is not picked up by another microphone, so a device
    /// capture that cannot start fails instead of falling back.
    public var letsDeviceKeyChooseMicrophone: Bool { self != .systemOnly }

    /// The policy a stored value names; nil when the value is a Mac input device's identifier. A value written before the
    /// policies existed is read as the policy that behaves as it did (docs/modules/App/persistent-state.md).
    public init?(storedValue: String?) {
        switch storedValue {
        case nil, Self.automatic.rawValue, "__system_default__":
            self = .automatic
        case Self.preferDevice.rawValue, "__slashvibe_automatic__", "__slashvibe_uac__":
            self = .preferDevice
        case Self.systemOnly.rawValue:
            self = .systemOnly
        default:
            return nil
        }
    }
}
