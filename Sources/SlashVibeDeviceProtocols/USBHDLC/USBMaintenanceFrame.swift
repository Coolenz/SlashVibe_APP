import Foundation

/// One maintenance operation on address 5.
/// Firmware: `components/sv_hostlink/include/hostlink/maintenance_request.h`.
public enum USBMaintenanceOperation: UInt8, Sendable, Codable, Equatable {
    case capabilities = 0x01
    case screenBegin = 0x10
    case screenData = 0x11
    case screenEnd = 0x12
    case screenAbort = 0x13
    case screenStatus = 0x14
    case controllerBegin = 0x20
    case controllerData = 0x21
    case controllerEnd = 0x22
    case controllerAbort = 0x23
    case controllerStatus = 0x24
    case receiverBegin = 0x50
    case receiverData = 0x51
    case receiverEnd = 0x52
    case receiverAbort = 0x53
    case receiverStatus = 0x54
    case workflowDisplay = 0x70
}

public enum USBMaintenanceFrameError: Error, Sendable, Equatable {
    case zeroSequence
    case payloadTooLarge(Int)
    /// The reply structure does not match the firmware convention; the associated value is a human-readable reason.
    case malformed(String)
}

/// One request on address 5: operation, non-zero sequence number, parameters, and up to 512 bytes of data.
/// Firmware: `sv_maintenance_decode` in `components/sv_hostlink/src/maintenance/maintenance_frame.c`.
public struct USBMaintenanceRequest: Sendable, Equatable, Codable {
    public static let headerLength = 7
    public static let maximumPayloadLength = 512

    public let operation: USBMaintenanceOperation
    public let sequence: UInt16
    public let argument: UInt32
    public let payload: Data

    public init(
        operation: USBMaintenanceOperation,
        sequence: UInt16,
        argument: UInt32 = 0,
        payload: Data = Data()
    ) throws {
        guard sequence != 0 else { throw USBMaintenanceFrameError.zeroSequence }
        guard payload.count <= Self.maximumPayloadLength else {
            throw USBMaintenanceFrameError.payloadTooLarge(payload.count)
        }
        self.operation = operation
        self.sequence = sequence
        self.argument = argument
        self.payload = payload
    }

    /// Parses the body of one request frame. Requests the device does not handle (shorter than the request header, data over the limit, zero sequence number, unknown operation) all return nil.
    public init?(body: Data) {
        guard body.count >= Self.headerLength,
              body.count - Self.headerLength <= Self.maximumPayloadLength,
              let operation = USBMaintenanceOperation(rawValue: body[body.startIndex]),
              let request = try? USBMaintenanceRequest(
                operation: operation,
                sequence: Self.readUInt16(body, at: 1),
                argument: Self.readUInt32(body, at: 3),
                payload: Data(body.dropFirst(Self.headerLength)))
        else { return nil }
        self = request
    }

    public func encoded() -> Data {
        var body = Data(capacity: Self.headerLength + payload.count)
        body.append(operation.rawValue)
        Self.writeUInt16(sequence, to: &body)
        Self.writeUInt32(argument, to: &body)
        body.append(payload)
        return body
    }

    static func writeUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    static func writeUInt32(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    /// Reads 2 bytes starting at `offset`; both bytes must be within the range of `data`.
    static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
    }

    /// Reads 4 bytes starting at `offset`; all four bytes must be within the range of `data`.
    static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[data.startIndex + offset + $1]) << (8 * UInt32($1)) }
    }
}

/// Of the esp_err_t values the device gives in `0x81`, the ones the Mac uses to branch.
public enum USBMaintenanceESPError {
    public static let fail: UInt32 = 0xFFFF_FFFF
    public static let invalidState: UInt32 = 0x103
    public static let timeout: UInt32 = 0x107

    /// Human-readable name in failure diagnostics; values outside the table are given as-is in hexadecimal.
    public static func name(_ code: UInt32) -> String {
        if let name = names[code] { return name }
        return String(format: "0x%08X", code)
    }

    private static let names: [UInt32: String] = [
        fail: "ESP_FAIL",
        0x101: "ESP_ERR_NO_MEM",
        0x102: "ESP_ERR_INVALID_ARG",
        invalidState: "ESP_ERR_INVALID_STATE",
        0x104: "ESP_ERR_INVALID_SIZE",
        0x105: "ESP_ERR_NOT_FOUND",
        0x106: "ESP_ERR_NOT_SUPPORTED",
        timeout: "ESP_ERR_TIMEOUT",
        0x108: "ESP_ERR_INVALID_RESPONSE",
        0x109: "ESP_ERR_INVALID_CRC",
        0x10A: "ESP_ERR_INVALID_VERSION",
        0x10B: "ESP_ERR_INVALID_MAC",
        0x10C: "ESP_ERR_NOT_FINISHED",
        0x10D: "ESP_ERR_NOT_ALLOWED",
    ]
}

/// Receive state of Screen OTA (`0x82`). When idle, the partition is `"-"`.
public struct USBMaintenanceScreenStatus: Sendable, Equatable, Codable {
    public let active: Bool
    public let finished: Bool
    public let written: UInt32
    public let expected: UInt32
    public let partition: String

    public init(active: Bool, finished: Bool, written: UInt32, expected: UInt32, partition: String) {
        self.active = active
        self.finished = finished
        self.written = written
        self.expected = expected
        self.partition = partition
    }
}

/// State of the TX/RX bridge (`0x84`). Each request gets at least one reply, and the last one is followed by an ACK or an error.
public struct USBMaintenanceBridgeStatus: Sendable, Equatable, Codable {
    /// 0 RUNNING, 1 ENTERING, 2 READY, 3 RECEIVING, 4 VERIFYING, 5 BURNING, 6 REBOOT_PENDING, 7 ABORTING;
    /// From 0x80 up are failure states.
    public let state: UInt8
    public let detail: UInt8
    public let nextOffset: UInt32
    public let maximumChunkLength: UInt16
    /// Version of the controller or receiver; 0 means the device is online but reports no version.
    public let revision: UInt32

    public init(state: UInt8, detail: UInt8, nextOffset: UInt32, maximumChunkLength: UInt16, revision: UInt32) {
        self.state = state
        self.detail = detail
        self.nextOffset = nextOffset
        self.maximumChunkLength = maximumChunkLength
        self.revision = revision
    }
}

extension USBMaintenanceBridgeStatus: CustomStringConvertible {
    /// The `key=value` form used for "what the device itself says" in failure diagnostics.
    public var description: String {
        String(format: "state=0x%02x detail=0x%02x next=%u max_chunk=%u revision=0x%08x",
               state, detail, nextOffset, maximumChunkLength, revision)
    }
}

/// The device's reply to a maintenance request. `operation` and `sequence` echo the request it belongs to;
/// the same request may receive several replies (END's ACK and DONE, the intermediate states and final state of a bridge request).
public struct USBMaintenanceResult: Sendable, Equatable, Codable {
    public let operation: USBMaintenanceOperation
    public let sequence: UInt16
    public let detail: USBMaintenanceResultDetail

    public init(operation: USBMaintenanceOperation, sequence: UInt16, detail: USBMaintenanceResultDetail) {
        self.operation = operation
        self.sequence = sequence
        self.detail = detail
    }

    /// Whether this is a reply to this request.
    public func answers(_ request: USBMaintenanceRequest) -> Bool {
        operation == request.operation && sequence == request.sequence
    }
}

public enum USBMaintenanceResultDetail: Sendable, Equatable, Codable {
    case acknowledgement(argument: UInt32, acceptedLength: UInt16)
    case rejected(code: UInt32, reason: String)
    case screenStatus(USBMaintenanceScreenStatus)
    case screenDone(written: UInt32, partition: String)
    case bridge(USBMaintenanceBridgeStatus)
    case capabilities(USBMaintenanceCapabilities)

    /// Error code and reason of `0x81`, of the form `ESP_ERR_INVALID_STATE: maintenance outcome uncertain; QUERY only`.
    public var rejectionDescription: String? {
        guard case .rejected(let code, let reason) = self else { return nil }
        return "\(USBMaintenanceESPError.name(code)): \(reason)"
    }
}

/// Maintenance capabilities (`0x85`). Firmware: `sv_maintenance_capabilities`.
public struct USBMaintenanceCapabilities: Sendable, Equatable, Codable {
    public let maximumBlockLength: UInt16
    public let flags: UInt16
    public let screenLayout: USBMaintenanceScreenLayout?

    public init(maximumBlockLength: UInt16, flags: UInt16, screenLayout: USBMaintenanceScreenLayout? = nil) {
        self.maximumBlockLength = maximumBlockLength
        self.flags = flags
        self.screenLayout = screenLayout
    }

    public var supportsScreenOTA: Bool { flags & 0x01 != 0 }
    public var supportsControllerOTA: Bool { flags & 0x02 != 0 }
    public var supportsReceiverOTA: Bool { flags & 0x04 != 0 }
    public var supportsWorkflowDisplay: Bool { flags & 0x10 != 0 }
}

public struct USBMaintenanceScreenLayout: Sendable, Equatable, Codable {
    public let appSlotByteCount: UInt32
    public let layoutSHA256: String
    public let profile: String

    public init(appSlotByteCount: UInt32, layoutSHA256: String, profile: String) {
        self.appSlotByteCount = appSlotByteCount
        self.layoutSHA256 = layoutSHA256
        self.profile = profile
    }

    /// The version, the two slot limits, the layout digest and the hardware profile all match what the Mac knows.
    public var isSupported: Bool {
        appSlotByteCount == UInt32(ScreenFirmwareLayout.appMaximum)
            && layoutSHA256 == ScreenFirmwareLayout.sha256
            && profile == ScreenFirmwareLayout.profile
    }
}

public enum USBMaintenanceCodec {
    /// Decodes the body of one reply frame on address 5. Throws `malformed` when the structure does not match the firmware convention.
    public static func decodeResult(_ body: Data) throws -> USBMaintenanceResult {
        func malformed(_ detail: String) -> USBMaintenanceFrameError { .malformed(detail) }
        func byte(_ offset: Int) -> UInt8 { body[body.startIndex + offset] }
        func text(from offset: Int) -> String? {
            String(data: body.suffix(from: body.startIndex + offset), encoding: .utf8)
        }
        guard body.count >= 4 else {
            throw malformed("result has \(body.count) bytes, fewer than the 4-byte header")
        }
        guard let operation = USBMaintenanceOperation(rawValue: byte(1)) else {
            throw malformed("result echoes unknown operation 0x\(String(byte(1), radix: 16))")
        }
        let sequence = USBMaintenanceRequest.readUInt16(body, at: 2)
        guard sequence != 0 else { throw malformed("result sequence is zero") }

        let detail: USBMaintenanceResultDetail
        switch byte(0) {
        case 0x80:
            guard body.count == 10 else { throw malformed("acknowledgement has \(body.count) bytes") }
            detail = .acknowledgement(
                argument: USBMaintenanceRequest.readUInt32(body, at: 4),
                acceptedLength: USBMaintenanceRequest.readUInt16(body, at: 8))
        case 0x81:
            guard body.count >= 8, let reason = text(from: 8) else {
                throw malformed("rejection has \(body.count) bytes")
            }
            detail = .rejected(code: USBMaintenanceRequest.readUInt32(body, at: 4), reason: reason)
        case 0x82:
            guard body.count >= 14, byte(4) <= 1, byte(5) <= 1 else {
                throw malformed("screen status has \(body.count) bytes")
            }
            let written = USBMaintenanceRequest.readUInt32(body, at: 6)
            let expected = USBMaintenanceRequest.readUInt32(body, at: 10)
            guard written <= expected, let partition = text(from: 14), !partition.isEmpty else {
                throw malformed("screen status written=\(written) expected=\(expected) partition=\(text(from: 14) ?? "nil")")
            }
            detail = .screenStatus(USBMaintenanceScreenStatus(
                active: byte(4) == 1, finished: byte(5) == 1,
                written: written, expected: expected, partition: partition))
        case 0x83:
            guard body.count >= 8, let partition = text(from: 8), !partition.isEmpty else {
                throw malformed("screen done has \(body.count) bytes")
            }
            detail = .screenDone(written: USBMaintenanceRequest.readUInt32(body, at: 4), partition: partition)
        case 0x84:
            guard body.count == 16 else { throw malformed("bridge status has \(body.count) bytes") }
            detail = .bridge(USBMaintenanceBridgeStatus(
                state: byte(4), detail: byte(5),
                nextOffset: USBMaintenanceRequest.readUInt32(body, at: 6),
                maximumChunkLength: USBMaintenanceRequest.readUInt16(body, at: 10),
                revision: USBMaintenanceRequest.readUInt32(body, at: 12)))
        case 0x85:
            guard body.count >= 8 else { throw malformed("capabilities have \(body.count) bytes") }
            let flags = USBMaintenanceRequest.readUInt16(body, at: 6)
            let layout: USBMaintenanceScreenLayout?
            if flags & 0x80 != 0 {
                guard flags & 0x08 == 0, body.count > 44,
                      let profile = text(from: 44), !profile.isEmpty else {
                    throw malformed("Screen layout capabilities have \(body.count) bytes")
                }
                layout = USBMaintenanceScreenLayout(
                    appSlotByteCount: USBMaintenanceRequest.readUInt32(body, at: 8),
                    layoutSHA256: Self.hex(body, from: 12, count: 32),
                    profile: profile
                )
            } else {
                // This reply permits TX/RX bridging but lacks the layout required to install a Screen image.
                guard (flags & 0x08 == 0 && body.count == 8)
                    || (flags & 0x08 != 0 && body.count > 49 && byte(8) == 1
                        && text(from: 49)?.isEmpty == false) else {
                    throw malformed("capabilities have \(body.count) bytes")
                }
                layout = nil
            }
            detail = .capabilities(USBMaintenanceCapabilities(
                maximumBlockLength: USBMaintenanceRequest.readUInt16(body, at: 4),
                flags: flags, screenLayout: layout))
        default:
            throw malformed("unknown result kind 0x\(String(byte(0), radix: 16))")
        }
        return USBMaintenanceResult(operation: operation, sequence: sequence, detail: detail)
    }

    private static func hex(_ data: Data, from offset: Int, count: Int) -> String {
        data[data.startIndex + offset ..< data.startIndex + offset + count]
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
