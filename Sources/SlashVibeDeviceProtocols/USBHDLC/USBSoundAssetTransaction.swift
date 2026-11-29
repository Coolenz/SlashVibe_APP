import Foundation

/// Sound asset transaction on address 1. The body starts with slot u8 and request ID u32, and all frames of one transaction share one ID;
/// the device replies with a terminal state in `0x38`.
public enum USBSoundAssetTransaction {
    /// Upper limit of raw bytes of a single DATA frame; the whole frame body is still far below the per-frame limit of 2304 bytes.
    public static let maximumDataByteCount = 512
    /// Result body: type, slot, request ID, result.
    public static let resultByteCount = 10

    public static func beginPayload(
        slot: ScreenSoundSlot,
        requestID: UInt32,
        length: UInt32,
        sha256: Data
    ) -> Data {
        var payload = Data([slot.rawValue])
        payload.append(USBBinaryCodec.uint32(requestID))
        payload.append(USBBinaryCodec.uint32(length))
        payload.append(sha256)
        return payload
    }

    public static func dataPayload(
        slot: ScreenSoundSlot,
        requestID: UInt32,
        offset: UInt32,
        bytes: Data
    ) -> Data {
        var payload = Data([slot.rawValue])
        payload.append(USBBinaryCodec.uint32(requestID))
        payload.append(USBBinaryCodec.uint32(offset))
        payload.append(bytes)
        return payload
    }

    public static func commandPayload(
        slot: ScreenSoundSlot,
        requestID: UInt32
    ) -> Data {
        var payload = Data([slot.rawValue])
        payload.append(USBBinaryCodec.uint32(requestID))
        return payload
    }

    public static func result(from body: Data) -> USBSoundAssetResult? {
        guard body.count == resultByteCount,
              body.first == USBDeviceBusinessType.soundAssetResult.rawValue,
              let slot = ScreenSoundSlot(rawValue: body[1]),
              let requestID = USBBinaryCodec.readUInt32(body, offset: 2),
              let code = USBBinaryCodec.readUInt32(body, offset: 6) else { return nil }
        return USBSoundAssetResult(
            slot: slot,
            requestID: requestID,
            errorCode: Int32(bitPattern: code)
        )
    }
}

public struct USBSoundAssetResult: Equatable, Sendable {
    public let slot: ScreenSoundSlot
    public let requestID: UInt32
    /// Device error code; zero means committed.
    public let errorCode: Int32

    public init(slot: ScreenSoundSlot, requestID: UInt32, errorCode: Int32) {
        self.slot = slot
        self.requestID = requestID
        self.errorCode = errorCode
    }
}
