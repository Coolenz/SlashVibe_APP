import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

struct CDCRuntimeAuthoritySnapshot: Sendable {
    let connection: any CDCConnection
    let binding: CDCSessionBinding
    let permit: CDCWritePermit
    let sequence: UInt16
}

struct CDCRuntimeLease: Sendable {
    let binding: CDCSessionBinding
    let generation: UInt64
    let sequence: UInt16
    let writePermit: CDCWritePermit
    fileprivate let connection: any CDCConnection

    fileprivate init(_ snapshot: CDCRuntimeAuthoritySnapshot) {
        connection = snapshot.connection
        binding = snapshot.binding
        generation = snapshot.binding.generation
        sequence = snapshot.sequence
        writePermit = snapshot.permit
    }
}

/// The narrow authority surface shared by capability handlers.
///
/// It fences writes against the current runtime binding but deliberately owns
/// no retries, pending requests, capability state, or workflows.
final class CDCRuntimeGateway: @unchecked Sendable {
    typealias Acquire = @Sendable () throws -> CDCRuntimeAuthoritySnapshot
    typealias Validate = @Sendable (CDCRuntimeAuthoritySnapshot) -> Bool
    typealias ValidateBinding = @Sendable (CDCSessionBinding) -> Bool
    typealias Reconnect = @Sendable (
        _ connection: any CDCConnection,
        _ permit: CDCWritePermit,
        _ reason: String
    ) async -> Void

    private let writer: CDCWriter
    private let acquire: Acquire
    private let validate: Validate
    private let validateBinding: ValidateBinding
    private let reconnect: Reconnect

    init(
        writer: CDCWriter,
        acquire: @escaping Acquire,
        validate: @escaping Validate,
        validateBinding: @escaping ValidateBinding,
        reconnect: @escaping Reconnect
    ) {
        self.writer = writer
        self.acquire = acquire
        self.validate = validate
        self.validateBinding = validateBinding
        self.reconnect = reconnect
    }

    func acquireLease() throws -> CDCRuntimeLease {
        CDCRuntimeLease(try acquire())
    }

    /// Device business body at address 1: type number plus payload.
    static func deviceBusinessFrame(_ type: USBDeviceBusinessType, payload: Data) -> USBHDLCFrame {
        var body = Data([type.rawValue])
        body.append(payload)
        return USBHDLCFrame(address: .deviceBusiness, body: body)
    }

    func writeDeviceBusiness(
        _ type: USBDeviceBusinessType,
        payload: Data,
        using lease: CDCRuntimeLease,
        priority: CDCWritePriority = .control
    ) async throws {
        guard isCurrent(lease) else { throw CDCTransportError.staleWrite }
        try await writeRawData(
            USBHDLCFrameCodec.encode(Self.deviceBusinessFrame(type, payload: payload)),
            using: lease,
            priority: priority
        )
    }

    func writeRawData(
        _ data: Data,
        using lease: CDCRuntimeLease,
        priority: CDCWritePriority = .control
    ) async throws {
        guard isCurrent(lease) else { throw CDCTransportError.staleWrite }
        try await writer.write(
            data,
            to: lease.connection,
            permit: lease.writePermit,
            priority: priority
        )
    }

    /// Hand multiple frames to the serial writer as one `.snapshot` batch. Frames stay ordered within the batch,
    /// while `.control` priority writes may interleave between frames during inter-frame delays.
    func writeDeviceBusinessBatch(
        _ type: USBDeviceBusinessType,
        payloads: [Data],
        using leases: [CDCRuntimeLease],
        interFrameDelay: @escaping @Sendable () -> Duration
    ) async throws {
        guard let first = leases.first, payloads.count == leases.count,
              leases.allSatisfy({ $0.binding == first.binding && $0.writePermit == first.writePermit }) else {
            throw CDCTransportError.staleWrite
        }
        let frames = payloads.map {
            USBHDLCFrameCodec.encode(Self.deviceBusinessFrame(type, payload: $0))
        }
        try await writer.writeBatch(
            frames, to: first.connection, permit: first.writePermit,
            interFrameDelay: interFrameDelay,
            beforeFrame: { [self] index in
                guard isCurrent(leases[index]) else { throw CDCTransportError.staleWrite }
            })
    }

    func isCurrent(_ lease: CDCRuntimeLease) -> Bool {
        validate(CDCRuntimeAuthoritySnapshot(
            connection: lease.connection,
            binding: lease.binding,
            permit: lease.writePermit,
            sequence: lease.sequence
        ))
    }

    func isCurrent(_ binding: CDCSessionBinding) -> Bool {
        validateBinding(binding)
    }

    func requestReconnect(
        expectedPermit: CDCWritePermit,
        connection: any CDCConnection,
        reason: String
    ) async {
        await reconnect(connection, expectedPermit, reason)
    }

    func requestReconnect(for lease: CDCRuntimeLease, reason: String) async {
        await reconnect(lease.connection, lease.writePermit, reason)
    }
}
