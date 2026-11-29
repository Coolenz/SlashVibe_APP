import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Server-side type bindings for IPC op payloads. args/result are encoded directly as Domain types;
/// cross-wire representations whose shape differs from Domain (projection context, firmware session events)
/// define their wire shape here. The client side (SlashVibeInfrastructure) holds the peer binding;
/// the two sides share no code, and compatibility is pinned by contract tests.
///
/// `CDCProjectionContext` is not encoded directly: `CDCSessionBinding.source` is
/// an in-process identity, and the wire carries only sessionID + generation + deviceInfo; the client side rebuilds the binding with
/// the identity of the proxy object (a helper restart means a new proxy, and all old contexts are invalidated).
struct DeviceRuntimeIPCProjectionContextWire: Codable, Equatable {
    let sessionID: UInt64
    let generation: UInt64
    let deviceInfo: ScreenDeviceInfo

    init(_ context: CDCProjectionContext) {
        sessionID = context.binding.sessionID
        generation = context.binding.generation
        deviceInfo = context.deviceInfo
    }
}

struct DeviceRuntimeIPCSendHostDisplayStateArgs: Codable, Equatable {
    let state: HostDisplayPowerState
    let expectedGeneration: EndpointBindingGeneration
}

struct DeviceRuntimeIPCSendUserActionResultArgs: Codable, Equatable {
    let result: USBUserActionResult
    let expectedGeneration: EndpointBindingGeneration
}

struct DeviceRuntimeIPCSendOtherDictationResultArgs: Codable, Equatable {
    let result: USBOtherDictationResult
    let expectedGeneration: EndpointBindingGeneration
}

struct DeviceRuntimeIPCSendRecordingStateArgs: Codable, Equatable {
    let state: USBRecordingState
    let expectedGeneration: EndpointBindingGeneration
}

struct DeviceRuntimeIPCPublishProjectionArgs: Codable, Equatable {
    let frames: [ScreenPacketFrame]
    let context: DeviceRuntimeIPCProjectionContextWire
}

struct DeviceRuntimeIPCUploadSoundAssetArgs: Codable, Equatable {
    let slot: ScreenSoundSlot
    let pcm: Data
    let requestID: UInt32
}

struct DeviceRuntimeIPCClearSoundAssetArgs: Codable, Equatable {
    let slot: ScreenSoundSlot
    let requestID: UInt32
}

struct DeviceRuntimeIPCOTASendRequestArgs: Codable, Equatable {
    let sessionId: String
    let request: USBMaintenanceRequest
}

struct DeviceRuntimeIPCOTASendDebugCommandArgs: Codable, Equatable {
    let sessionId: String
    let command: String
}

struct DeviceRuntimeIPCPluginDisplaySubmitFrameArgs: Codable, Equatable {
    let jpeg: Data
}

struct DeviceRuntimeIPCFirmwareSessionEventWire: Codable, Equatable {
    let sessionId: String
    let event: FirmwareMaintenanceSessionEvent
}

struct DeviceRuntimeIPCRequestBoardLEDArgs: Codable, Equatable {
    /// nil queries the current state; non-nil sets it and waits for device confirmation.
    let enabled: Bool?
}

enum DeviceRuntimeIPCGlueError: Error, Equatable {
    case missingArgs
    case invalidArgs
}

enum DeviceRuntimeIPCJSON {
    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data?) throws -> T {
        guard let data else { throw DeviceRuntimeIPCGlueError.missingArgs }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DeviceRuntimeIPCGlueError.invalidArgs
        }
    }
}

enum DeviceRuntimeIPCErrorMapping {
    /// Domain error forwarding: domainTag takes the error case name (`String(describing:)` with the
    /// associated-value part removed), and the full description goes into detail. The glue on each side maintains the tag ↔ Domain error mapping.
    static func error(for thrown: Error) -> DeviceRuntimeIPCError {
        if let writerError = thrown as? CDCWriterError,
           case .waiterCapacityExceeded = writerError {
            return DeviceRuntimeIPCError(code: .capacityExceeded)
        }
        let description = String(describing: thrown)
        let tag = String(description.prefix { $0 != "(" && $0 != "[" })
        return DeviceRuntimeIPCError(code: .domainError, domainTag: tag, detail: description)
    }
}
