import Foundation
import SlashVibeDomain

public enum ScreenJoystickOrientation: String, Sendable, Equatable, Codable, CaseIterable {
    case normal
    case rotateRight90
    case upsideDown
    case rotateLeft90
    case mirrorHorizontal
    case mirrorHorizontalRotateRight90
    case mirrorHorizontalUpsideDown
    case mirrorHorizontalRotateLeft90
}

public enum ScreenStartupPreset: String, Sendable, Equatable, Codable, CaseIterable {
    case ps5
    case mac

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        switch try container.decode(String.self) {
        case Self.ps5.rawValue, "rise", "bloom":
            self = .ps5
        case Self.mac.rawValue, "signal":
            self = .mac
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown embedded Screen startup preset"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct ScreenSettingsValues: Sendable, Equatable, Codable {
    public var joystickOrientation: ScreenJoystickOrientation
    public var brightnessPercent: UInt8
    public var soundEffectsEnabled: Bool
    public var startupSoundEnabled: Bool
    public var startupPreset: ScreenStartupPreset

    public init(
        joystickOrientation: ScreenJoystickOrientation,
        brightnessPercent: UInt8,
        soundEffectsEnabled: Bool,
        startupSoundEnabled: Bool,
        startupPreset: ScreenStartupPreset
    ) {
        self.joystickOrientation = joystickOrientation
        self.brightnessPercent = brightnessPercent
        self.soundEffectsEnabled = soundEffectsEnabled
        self.startupSoundEnabled = startupSoundEnabled
        self.startupPreset = startupPreset
    }

    public static let wireDefaults = Self(
        joystickOrientation: .normal,
        brightnessPercent: 20,
        soundEffectsEnabled: false,
        startupSoundEnabled: false,
        startupPreset: .ps5
    )
}

public struct ScreenSettingsSnapshot: Sendable, Equatable, Codable {
    public let revision: UInt32
    public let values: ScreenSettingsValues

    public init(revision: UInt32, values: ScreenSettingsValues) {
        self.revision = revision
        self.values = values
    }
}

public enum ScreenSettingsField: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case joystickOrientation
    case brightness
    case soundEffects
    case startupSound
    case startupPreset
}

public typealias ScreenSettingsFieldMask = Set<ScreenSettingsField>

public extension Set where Element == ScreenSettingsField {
    static var known: Self { Set(ScreenSettingsField.allCases) }
}

public enum ScreenSettingsCommandKind: String, Sendable, Equatable, Codable {
    case getSnapshot
    case applyPatch
}

public struct ScreenSettingsCommand: Sendable, Equatable, Codable {
    public let kind: ScreenSettingsCommandKind
    public let requestID: UInt32
    public let expectedRevision: UInt32
    public let fieldMask: ScreenSettingsFieldMask
    public let values: ScreenSettingsValues

    public init(
        kind: ScreenSettingsCommandKind,
        requestID: UInt32,
        expectedRevision: UInt32 = 0,
        fieldMask: ScreenSettingsFieldMask = [],
        values: ScreenSettingsValues
    ) {
        self.kind = kind
        self.requestID = requestID
        self.expectedRevision = expectedRevision
        self.fieldMask = fieldMask
        self.values = values
    }
}

public enum ScreenSettingsResponseKind: String, Sendable, Equatable, Codable {
    case snapshot
    case patchResult
}

public enum ScreenSettingsStatus: String, Sendable, Equatable, Codable {
    case ok
    case invalidRequest
    case unsupportedCommand
    case unsupportedSchema
    case unknownField
    case unsupportedField
    case invalidValue
    case revisionConflict
    case applyFailed
    case persistFailed
    case requestIDReused
    case busy
}

public struct ScreenSettingsResponse: Sendable, Equatable, Codable {
    public let kind: ScreenSettingsResponseKind
    public let status: ScreenSettingsStatus
    public let requestID: UInt32
    public let authoritativeSnapshot: ScreenSettingsSnapshot
    public let fieldMask: ScreenSettingsFieldMask
    public let detail: UInt32

    public init(
        kind: ScreenSettingsResponseKind,
        status: ScreenSettingsStatus,
        requestID: UInt32,
        authoritativeSnapshot: ScreenSettingsSnapshot,
        fieldMask: ScreenSettingsFieldMask,
        detail: UInt32
    ) {
        self.kind = kind
        self.status = status
        self.requestID = requestID
        self.authoritativeSnapshot = authoritativeSnapshot
        self.fieldMask = fieldMask
        self.detail = detail
    }
}

public protocol ScreenSettingsTransport: Sendable {
    var settingsResponses: AsyncStream<ScreenSettingsResponse> { get }
    var connectionStates: AsyncStream<ScreenConnectionState> { get }

    func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws
    func uploadSoundAsset(
        slot: ScreenSoundSlot,
        pcm: Data,
        requestID: UInt32
    ) async throws
    func clearSoundAsset(
        slot: ScreenSoundSlot,
        requestID: UInt32
    ) async throws
}

public extension ScreenSettingsTransport {
    func uploadSoundAsset(
        slot: ScreenSoundSlot,
        pcm: Data,
        requestID: UInt32
    ) async throws {
        _ = slot
        _ = pcm
        _ = requestID
        throw ScreenSettingsTransportCapabilityError.unsupported
    }

    func clearSoundAsset(
        slot: ScreenSoundSlot,
        requestID: UInt32
    ) async throws {
        _ = slot
        _ = requestID
        throw ScreenSettingsTransportCapabilityError.unsupported
    }
}

public enum ScreenSettingsTransportCapabilityError: Error, Sendable {
    case unsupported
}

public enum ScreenSoundSlot: UInt8, CaseIterable, Sendable, Codable {
    case startup = 0
    case attention = 1
    case ready = 2
    case error = 3

    public var maximumDurationSeconds: Double {
        self == .startup ? 5 : 3
    }

    public var maximumPCMByteCount: Int {
        ScreenSoundAssetFormat.maximumPCMByteCount(
            for: maximumDurationSeconds
        )
    }
}

public enum ScreenSoundAssetFormat {
    public static let sampleRateHz = 32_000.0
    public static let channelCount = 1
    public static let bitsPerSample = 16
    public static let bytesPerSample = bitsPerSample / 8

    public static func maximumPCMFrameCount(for durationSeconds: Double) -> Int {
        Int(floor(durationSeconds * sampleRateHz))
    }

    public static func requiredPCMFrameCount(for durationSeconds: Double) -> Int {
        Int(ceil(durationSeconds * sampleRateHz))
    }

    public static func maximumPCMByteCount(for durationSeconds: Double) -> Int {
        maximumPCMFrameCount(for: durationSeconds) * bytesPerSample * channelCount
    }
}

public protocol ScreenSoundAssetPreparer: Sendable {
    func preparePCM(
        from url: URL,
        maximumDurationSeconds: Double
    ) async throws -> Data
}

public enum ScreenSettingsSyncPhase: String, Sendable, Equatable, Codable {
    case reconnecting
    case unsupported
    case loaded
    case saving
    case error
    case outcomeUnknown
}

public enum ScreenSettingsFailure: Sendable, Equatable, Codable {
    case transport
    case response(status: ScreenSettingsStatus, detail: UInt32)
    case responseTimeout
}

public struct ScreenSettingsSyncSnapshot: Sendable, Equatable, Codable {
    public let phase: ScreenSettingsSyncPhase
    public let authoritative: ScreenSettingsSnapshot?
    public let draft: ScreenSettingsValues?
    public let pendingRequestID: UInt32?
    public let failure: ScreenSettingsFailure?

    public init(
        phase: ScreenSettingsSyncPhase,
        authoritative: ScreenSettingsSnapshot?,
        draft: ScreenSettingsValues?,
        pendingRequestID: UInt32?,
        failure: ScreenSettingsFailure?
    ) {
        self.phase = phase
        self.authoritative = authoritative
        self.draft = draft
        self.pendingRequestID = pendingRequestID
        self.failure = failure
    }

    public static let reconnecting = Self(
        phase: .reconnecting,
        authoritative: nil,
        draft: nil,
        pendingRequestID: nil,
        failure: nil
    )
}
