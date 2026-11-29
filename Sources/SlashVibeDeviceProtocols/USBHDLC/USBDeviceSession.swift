import Foundation

/// Device business session on address 1: the host app sends `0x01` to bind a session ID, and the device replies `0x02` reporting its role and task capacity.
/// The device only accepts snapshots after binding; check the task capacity before sending a snapshot.
public enum USBDeviceSession {
    public static let bindType: UInt8 = 0x01
    public static let identityType: UInt8 = 0x02
    /// Role value the Screen application reports in the identity body.
    public static let screenRole: UInt8 = 1

    static let bindBodyLength = 9
    static let identityBodyLength = 11

    /// Body of `0x01`: type plus session ID. The session ID is non-zero; if the same ID is resent on the same connection, the device only resends its identity.
    public static func bindBody(sessionID: UInt64) -> Data {
        precondition(sessionID != 0, "device session ID must be nonzero")
        var body = Data(capacity: bindBodyLength)
        body.append(bindType)
        USBHDLCLittleEndian.append(sessionID, to: &body)
        return body
    }

    /// Decodes the body of `0x02`. Throws when the type, length or role does not match; the echoed session ID is compared by the caller against the ID used at binding.
    public static func decodeIdentity(_ body: Data) throws -> USBDeviceSessionIdentity {
        let start = body.startIndex
        guard body.count == identityBodyLength else { throw USBDeviceSessionError.invalidLength(body.count) }
        guard body[start] == identityType else { throw USBDeviceSessionError.unsupportedType(body[start]) }
        let role = body[body.index(start, offsetBy: 9)]
        guard role == screenRole else { throw USBDeviceSessionError.unsupportedRole(role) }
        return USBDeviceSessionIdentity(
            sessionID: USBHDLCLittleEndian.readUInt64(body, at: body.index(start, offsetBy: 1)),
            taskCapacity: body[body.index(start, offsetBy: 10)]
        )
    }
}

/// The device's answer to a binding request.
public struct USBDeviceSessionIdentity: Equatable, Sendable {
    /// The echoed session ID, which must equal the ID used at binding.
    public let sessionID: UInt64
    /// Number of tasks the device's task pool can hold.
    public let taskCapacity: UInt8

    public init(sessionID: UInt64, taskCapacity: UInt8) {
        self.sessionID = sessionID
        self.taskCapacity = taskCapacity
    }
}

public enum USBDeviceSessionError: Error, Equatable, Sendable {
    case invalidLength(Int)
    case unsupportedType(UInt8)
    case unsupportedRole(UInt8)
}
