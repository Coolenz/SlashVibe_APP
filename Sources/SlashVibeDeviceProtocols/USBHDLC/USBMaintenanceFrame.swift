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
    case resourceBegin = 0x60
    case resourceData = 0x61
    case resourceEnd = 0x62
    case resourceAbort = 0x63
    case resourceStatus = 0x64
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
    case resources(USBResourceTransactionStatus)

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
    /// Provided when capability bit 3 is set; the standalone Recovery and firmware without UI resource transactions do not have this section.
    public let resources: USBMaintenanceResourceLayout?

    public init(maximumBlockLength: UInt16, flags: UInt16, resources: USBMaintenanceResourceLayout?) {
        self.maximumBlockLength = maximumBlockLength
        self.flags = flags
        self.resources = resources
    }

    public var supportsScreenOTA: Bool { flags & 0b0000_0001 != 0 }
    public var supportsControllerOTA: Bool { flags & 0b0000_0010 != 0 }
    public var supportsReceiverOTA: Bool { flags & 0b0000_0100 != 0 }
    public var supportsUIResources: Bool { flags & 0b0000_1000 != 0 }
    public var supportsWorkflowDisplay: Bool { flags & 0b0001_0000 != 0 }
}

/// Slot layout available to UI resource transactions.
public struct USBMaintenanceResourceLayout: Sendable, Equatable, Codable {
    public let schema: UInt8
    public let assetSlotByteCount: UInt32
    public let appSlotByteCount: UInt32
    public let layoutSHA256: String
    public let profile: String

    public init(
        schema: UInt8, assetSlotByteCount: UInt32, appSlotByteCount: UInt32, layoutSHA256: String, profile: String
    ) {
        self.schema = schema
        self.assetSlotByteCount = assetSlotByteCount
        self.appSlotByteCount = appSlotByteCount
        self.layoutSHA256 = layoutSHA256
        self.profile = profile
    }

    /// The version, the two slot limits, the layout digest and the hardware profile all match what the Mac knows.
    public var isSupported: Bool {
        schema == 1
            && assetSlotByteCount == UInt32(ScreenUIResourceBundleCodec.assetsMaximum)
            && appSlotByteCount == UInt32(ScreenUIResourceBundleCodec.appMaximum)
            && layoutSHA256 == ScreenUIResourceBundleCodec.layout
            && ScreenUIResourceBundleCodec.profiles.contains(profile)
    }
}

/// State of a UI resource transaction (`0x86`).
/// Firmware: the `USB_OTA_BIN_TYPE_UI_ASSETS_STATUS` branch of `usb_ota_binary_adapter.c`.
public struct USBResourceTransactionStatus: Sendable, Equatable, Codable {
    public static let idleState: UInt8 = 0
    public static let receivingState: UInt8 = 1
    public static let verifyingState: UInt8 = 2
    public static let verifiedState: UInt8 = 3
    public static let failedState: UInt8 = 4
    public static let abortedState: UInt8 = 5

    public let state: UInt8
    /// Application slot number: 0, 1; 2 is the factory partition; 255 means unknown.
    public let runningSlot: UInt8
    public let configuredSlot: UInt8
    /// The application slot number the transaction will write to; when no transaction is in progress, it is the next update partition.
    public let targetSlot: UInt8
    public let accepted: UInt32
    public let durable: UInt32
    public let expected: UInt32
    /// The 32 bytes of the bundle ID while a transaction is in progress.
    public let bundleID: Data?

    public init(
        state: UInt8, runningSlot: UInt8, configuredSlot: UInt8, targetSlot: UInt8,
        accepted: UInt32, durable: UInt32, expected: UInt32, bundleID: Data?
    ) {
        self.state = state
        self.runningSlot = runningSlot
        self.configuredSlot = configuredSlot
        self.targetSlot = targetSlot
        self.accepted = accepted
        self.durable = durable
        self.expected = expected
        self.bundleID = bundleID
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
            guard flags & 0b0000_1000 != 0 else {
                guard body.count == 8 else {
                    throw malformed("capabilities without UI resources have \(body.count) bytes")
                }
                detail = .capabilities(USBMaintenanceCapabilities(
                    maximumBlockLength: USBMaintenanceRequest.readUInt16(body, at: 4),
                    flags: flags, resources: nil))
                break
            }
            guard body.count >= 49, byte(8) == 1, let profile = text(from: 49), !profile.isEmpty else {
                throw malformed("capabilities with UI resources have \(body.count) bytes")
            }
            detail = .capabilities(USBMaintenanceCapabilities(
                maximumBlockLength: USBMaintenanceRequest.readUInt16(body, at: 4),
                flags: flags,
                resources: USBMaintenanceResourceLayout(
                    schema: byte(8),
                    assetSlotByteCount: USBMaintenanceRequest.readUInt32(body, at: 9),
                    appSlotByteCount: USBMaintenanceRequest.readUInt32(body, at: 13),
                    layoutSHA256: Self.hex(body, from: 17, count: 32),
                    profile: profile)))
        case 0x86:
            guard body.count == 20 || body.count == 52, byte(4) <= Self.resourceStateMaximum,
                [byte(5), byte(6), byte(7)].allSatisfy(Self.isSlot) else {
                throw malformed("resource status has \(body.count) bytes")
            }
            detail = .resources(USBResourceTransactionStatus(
                state: byte(4), runningSlot: byte(5), configuredSlot: byte(6), targetSlot: byte(7),
                accepted: USBMaintenanceRequest.readUInt32(body, at: 8),
                durable: USBMaintenanceRequest.readUInt32(body, at: 12),
                expected: USBMaintenanceRequest.readUInt32(body, at: 16),
                bundleID: body.count == 52 ? Data(body.suffix(from: body.startIndex + 20)) : nil))
        default:
            throw malformed("unknown result kind 0x\(String(byte(0), radix: 16))")
        }
        return USBMaintenanceResult(operation: operation, sequence: sequence, detail: detail)
    }

    private static let resourceStateMaximum: UInt8 = 5

    private static func isSlot(_ value: UInt8) -> Bool {
        value <= 2 || value == 255
    }

    private static func hex(_ data: Data, from offset: Int, count: Int) -> String {
        data[data.startIndex + offset ..< data.startIndex + offset + count]
            .map { String(format: "%02x", $0) }
            .joined()
    }
}
