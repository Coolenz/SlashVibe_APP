import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct ScreenFirmwareMaintenanceTransferConfiguration: Sendable, Equatable {
    public let localPayloadCap: Int
    public let responseTimeout: Duration

    public init(
        localPayloadCap: Int = 512,
        responseTimeout: Duration = .seconds(15)
    ) {
        self.localPayloadCap = localPayloadCap
        self.responseTimeout = responseTimeout
    }
}

/// Host driver for P4 application updates over maintenance address 5.
/// STATUS reconciliation after a lost DATA reply follows the firmware sender in `scripts/send_usb_ota.py`.
public actor ScreenFirmwareMaintenanceTransfer: ScreenFirmwareTransferPort {
    /// Maximum number of recovery windows for lost DATA replies in one install.
    private static let dataRecoveryLimit = 6

    private struct PreparedState {
        let targetPartition: String
        let imageByteCount: Int
        var endAttempted: Bool
    }

    private let provider: any FirmwareMaintenanceSessionStarter
    private let configuration: ScreenFirmwareMaintenanceTransferConfiguration

    private var session: (any FirmwareMaintenanceSession)?
    private var eventTask: Task<Void, Never>?
    private var mailbox: MaintenanceResultMailbox?
    private var sequence: UInt16 = 0
    private var preparedState: PreparedState?
    private var dataRecoveriesRemaining = 0

    public init(
        provider: any FirmwareMaintenanceSessionStarter,
        configuration: ScreenFirmwareMaintenanceTransferConfiguration = .init()
    ) {
        self.provider = provider
        self.configuration = configuration
    }

    public func prepare(
        image: ScreenFirmwareImageArtifact,
        progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void
    ) async throws -> ScreenFirmwarePreparedTransfer {
        guard session == nil else {
            throw ScreenFirmwareMaintenanceTransferError.operationAlreadyActive
        }
        guard configuration.localPayloadCap > 0 else {
            throw ScreenFirmwareMaintenanceTransferError.invalidLocalPayloadCap(
                configuration.localPayloadCap
            )
        }
        guard configuration.responseTimeout > .zero else {
            throw ScreenFirmwareMaintenanceTransferError.invalidResponseTimeout
        }
        guard !image.contents.isEmpty,
              image.contents.count <= ScreenFirmwareLayout.appMaximum else {
            throw ScreenFirmwareMaintenanceTransferError.invalidImageSize(image.contents.count)
        }
        guard image.contents.count == image.metadata.byteCount else {
            throw ScreenFirmwareMaintenanceTransferError.imageSizeMismatch(
                metadata: image.metadata.byteCount,
                contents: image.contents.count
            )
        }
        let requiredLayout = try image.metadata.requireInstallableLayout()
        let digest = try Self.digestBytes(from: image.metadata.sha256)
        guard Data(SHA256.hash(data: image.contents)) == digest else {
            throw ScreenFirmwareMaintenanceTransferError.imageDigestMismatch
        }
        let acquiredSession = try await provider.acquireFirmwareUpdateSession()
        session = acquiredSession
        sequence = 0
        preparedState = nil
        dataRecoveriesRemaining = Self.dataRecoveryLimit
        installEventPump(for: acquiredSession)

        let capabilities = try await exchangeCapabilities()
        guard let layout = capabilities.screenLayout, layout.isSupported,
              layout.layoutSHA256 == requiredLayout else {
            throw ScreenFirmwareLayoutError.deviceRequiresROMMigration
        }
        let chunkSize = min(Int(capabilities.maximumBlockLength), configuration.localPayloadCap)
        // The previous session may still be hanging on the device (the App crashed mid-transfer, the device was not powered off). ABORT is idempotent,
        // and with no session the device likewise replies ACK; clear it first so the new BEGIN is not rejected.
        try await abortStaleSession()

        try await exchangeAcknowledgement(
            .screenBegin,
            argument: UInt32(image.contents.count),
            payload: digest
        )

        var offset = 0
        while offset < image.contents.count {
            let end = min(offset + chunkSize, image.contents.count)
            try await sendImageData(
                offset: offset,
                chunk: image.contents.subdata(in: offset..<end),
                imageByteCount: image.contents.count
            )
            offset = end
            await progress(ScreenFirmwareTransferProgress(
                completedByteCount: offset,
                totalByteCount: image.contents.count
            ))
        }

        let status = try await exchangeScreenStatus()
        guard status.active,
              !status.finished,
              status.written == UInt32(image.contents.count),
              status.expected == UInt32(image.contents.count),
              ["ota_0", "ota_1"].contains(status.partition) else {
            throw ScreenFirmwareMaintenanceTransferError.incompleteTransferStatus(
                written: Int(status.written),
                expected: Int(status.expected),
                active: status.active,
                finished: status.finished,
                partition: status.partition
            )
        }
        let transferProgress = ScreenFirmwareTransferProgress(
            completedByteCount: image.contents.count,
            totalByteCount: image.contents.count
        )
        preparedState = PreparedState(
            targetPartition: status.partition,
            imageByteCount: image.contents.count,
            endAttempted: false
        )
        return ScreenFirmwarePreparedTransfer(
            targetPartition: status.partition,
            progress: transferProgress
        )
    }

    /// Clear a receive session that may remain on the device. The device likewise replies ACK when it has no active session;
    /// when a bundle transaction is incomplete it may reply with an error, which is left for BEGIN to report.
    private func abortStaleSession() async throws {
        let request = try makeRequest(.screenAbort)
        try await send(request)
        let deadline = responseDeadline()
        while true {
            switch try await nextResult(deadline: deadline, for: request).detail {
            case .acknowledgement, .rejected:
                return
            default:
                continue
            }
        }
    }

    public func sendActivationEnd() async throws {
        guard var state = preparedState else {
            throw ScreenFirmwareMaintenanceTransferError.transferNotPrepared
        }
        guard !state.endAttempted else {
            throw ScreenFirmwareMaintenanceTransferError.activationEndAlreadyAttempted
        }
        state.endAttempted = true
        preparedState = state
        let imageByteCount = UInt32(state.imageByteCount)
        let targetPartition = state.targetPartition

        let request = try makeRequest(.screenEnd)
        try await send(request)

        // Both ACK and DONE must arrive, in no fixed order.
        var acknowledged = false
        var done = false
        let deadline = responseDeadline()
        while !acknowledged || !done {
            let result = try await nextResult(deadline: deadline, for: request)
            switch result.detail {
            case .acknowledgement(let argument, let acceptedLength) where !acknowledged:
                try validateAcknowledgement(
                    argument: imageByteCount, acceptedLength: 0,
                    receivedArgument: argument, receivedLength: acceptedLength)
                acknowledged = true
            case .screenDone(let written, let partition):
                guard written == imageByteCount, partition == targetPartition else {
                    throw ScreenFirmwareMaintenanceTransferError.invalidDoneEvidence(
                        partition: partition,
                        byteCount: Int(written)
                    )
                }
                done = true
            case .rejected:
                throw deviceRejection(result)
            default:
                throw unexpectedResult(result)
            }
        }
    }

    public func release() async {
        guard let activeSession = session else { return }
        session = nil
        preparedState = nil
        sequence = 0
        mailbox = nil
        eventTask?.cancel()
        eventTask = nil
        await activeSession.release()
    }

    private func installEventPump(for session: any FirmwareMaintenanceSession) {
        let mailbox = MaintenanceResultMailbox(overflowError: ScreenFirmwareMaintenanceTransferError.responseOverflow)
        self.mailbox = mailbox
        eventTask = Task {
            for await event in session.events {
                if Task.isCancelled { break }
                switch event {
                case .result(let result):
                    await mailbox.yield(result)
                case .connected, .line:
                    continue
                case .disconnected(let reason):
                    await mailbox.finish(ScreenFirmwareMaintenanceTransferError.disconnected(reason))
                    return
                }
            }
            await mailbox.finish(ScreenFirmwareMaintenanceTransferError.responseStreamEnded)
        }
    }

    /// Send one block of image data. When the reply is lost, ask STATUS first: if the device has written to the end of this block, only the ACK was lost;
    /// if it stopped at the start of this block, the block did not arrive and is resent. Any other offset, or the receive transaction no longer existing, is handled as a failure.
    private func sendImageData(offset: Int, chunk: Data, imageByteCount: Int) async throws {
        while true {
            do {
                try await exchangeAcknowledgement(.screenData, argument: UInt32(offset), payload: chunk)
                return
            } catch ScreenFirmwareMaintenanceTransferError.responseTimeout {
                guard dataRecoveriesRemaining > 0 else {
                    throw ScreenFirmwareMaintenanceTransferError.responseTimeout
                }
                dataRecoveriesRemaining -= 1
                let status = try await exchangeScreenStatus()
                guard status.active, status.expected == UInt32(imageByteCount) else {
                    throw ScreenFirmwareMaintenanceTransferError.incompleteTransferStatus(
                        written: Int(status.written),
                        expected: Int(status.expected),
                        active: status.active,
                        finished: status.finished,
                        partition: status.partition
                    )
                }
                if status.written == UInt32(offset + chunk.count) { return }
                guard status.written == UInt32(offset) else {
                    throw ScreenFirmwareMaintenanceTransferError.incompleteTransferStatus(
                        written: Int(status.written),
                        expected: Int(status.expected),
                        active: status.active,
                        finished: status.finished,
                        partition: status.partition
                    )
                }
            }
        }
    }

    private func exchangeCapabilities() async throws -> USBMaintenanceCapabilities {
        let result = try await exchange(try makeRequest(.capabilities, argument: 1))
        switch result.detail {
        case .capabilities(let capabilities):
            guard capabilities.supportsScreenOTA,
                  (1...USBMaintenanceRequest.maximumPayloadLength).contains(Int(capabilities.maximumBlockLength)) else {
                throw ScreenFirmwareMaintenanceTransferError.unsupportedDevice
            }
            return capabilities
        case .rejected(let code, _) where code == 0x102 || code == 0x106:
            throw ScreenFirmwareLayoutError.deviceRequiresROMMigration
        case .rejected:
            throw deviceRejection(result)
        default:
            throw unexpectedResult(result)
        }
    }

    private func exchangeScreenStatus() async throws -> USBMaintenanceScreenStatus {
        let result = try await exchange(try makeRequest(.screenStatus))
        switch result.detail {
        case .screenStatus(let status):
            return status
        case .rejected:
            throw deviceRejection(result)
        default:
            throw unexpectedResult(result)
        }
    }

    private func exchangeAcknowledgement(
        _ operation: USBMaintenanceOperation,
        argument: UInt32 = 0,
        payload: Data = Data()
    ) async throws {
        let request = try makeRequest(operation, argument: argument, payload: payload)
        let result = try await exchange(request)
        switch result.detail {
        case .acknowledgement(let receivedArgument, let receivedLength):
            try validateAcknowledgement(
                argument: argument,
                acceptedLength: payload.count,
                receivedArgument: receivedArgument,
                receivedLength: receivedLength)
        case .rejected:
            throw deviceRejection(result)
        default:
            throw unexpectedResult(result)
        }
    }

    /// Send one request and wait for the first reply to it.
    private func exchange(_ request: USBMaintenanceRequest) async throws -> USBMaintenanceResult {
        try await send(request)
        return try await nextResult(deadline: responseDeadline(), for: request)
    }

    private func send(_ request: USBMaintenanceRequest) async throws {
        guard let mailbox else {
            throw ScreenFirmwareMaintenanceTransferError.operationNotActive
        }
        try await mailbox.beginRequest()
        try await requireSession().send(request)
    }

    private func makeRequest(
        _ operation: USBMaintenanceOperation,
        argument: UInt32 = 0,
        payload: Data = Data()
    ) throws -> USBMaintenanceRequest {
        sequence = Self.nextSequence(after: sequence)
        return try USBMaintenanceRequest(
            operation: operation,
            sequence: sequence,
            argument: argument,
            payload: payload
        )
    }

    private func requireSession() throws -> any FirmwareMaintenanceSession {
        guard let session else {
            throw ScreenFirmwareMaintenanceTransferError.operationNotActive
        }
        return session
    }

    /// The next reply to `request`; late replies to other requests are skipped.
    private func nextResult(
        deadline: ContinuousClock.Instant,
        for request: USBMaintenanceRequest
    ) async throws -> USBMaintenanceResult {
        while true {
            let result = try await nextResult(deadline: deadline)
            if result.answers(request) { return result }
        }
    }

    private func nextResult(deadline: ContinuousClock.Instant) async throws -> USBMaintenanceResult {
        guard let mailbox else {
            throw ScreenFirmwareMaintenanceTransferError.operationNotActive
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else {
            throw ScreenFirmwareMaintenanceTransferError.responseTimeout
        }
        return try await withThrowingTaskGroup(of: USBMaintenanceResult.self) { group in
            group.addTask {
                try await mailbox.next()
            }
            group.addTask {
                try await Task.sleep(for: remaining)
                throw ScreenFirmwareMaintenanceTransferError.responseTimeout
            }
            guard let result = try await group.next() else {
                throw ScreenFirmwareMaintenanceTransferError.responseStreamEnded
            }
            group.cancelAll()
            return result
        }
    }

    private func responseDeadline() -> ContinuousClock.Instant {
        ContinuousClock.now.advanced(by: configuration.responseTimeout)
    }

    private func validateAcknowledgement(
        argument: UInt32,
        acceptedLength: Int,
        receivedArgument: UInt32,
        receivedLength: UInt16
    ) throws {
        guard receivedArgument == argument else {
            throw ScreenFirmwareMaintenanceTransferError.invalidAcknowledgement(
                "argument \(receivedArgument) does not match \(argument)"
            )
        }
        guard Int(receivedLength) == acceptedLength else {
            throw ScreenFirmwareMaintenanceTransferError.invalidAcknowledgement(
                "payload length \(receivedLength) does not match \(acceptedLength)"
            )
        }
    }

    private func deviceRejection(_ result: USBMaintenanceResult) -> ScreenFirmwareMaintenanceTransferError {
        .deviceRejected(result.detail.rejectionDescription ?? "rejection without a reason")
    }

    private func unexpectedResult(_ result: USBMaintenanceResult) -> ScreenFirmwareMaintenanceTransferError {
        .unexpectedResult("operation 0x\(String(result.operation.rawValue, radix: 16)) was answered with \(result.detail)")
    }

    private static func nextSequence(after current: UInt16) -> UInt16 {
        let next = current &+ 1
        return next == 0 ? 1 : next
    }

    private static func digestBytes(from hex: String) throws -> Data {
        guard hex.count == 64 else {
            throw ScreenFirmwareMaintenanceTransferError.invalidDigest
        }
        var result = Data(capacity: 32)
        var index = hex.startIndex
        for _ in 0..<32 {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw ScreenFirmwareMaintenanceTransferError.invalidDigest
            }
            result.append(byte)
            index = next
        }
        return result
    }
}

public enum ScreenFirmwareMaintenanceTransferError: Error, Sendable, Equatable, LocalizedError {
    case operationAlreadyActive
    case operationNotActive
    case transferNotPrepared
    case activationEndAlreadyAttempted
    case invalidLocalPayloadCap(Int)
    case invalidResponseTimeout
    case invalidImageSize(Int)
    case imageSizeMismatch(metadata: Int, contents: Int)
    case invalidDigest
    case imageDigestMismatch
    case unsupportedDevice
    case invalidAcknowledgement(String)
    case incompleteTransferStatus(
        written: Int,
        expected: Int,
        active: Bool,
        finished: Bool,
        partition: String
    )
    case invalidDoneEvidence(partition: String, byteCount: Int)
    case deviceRejected(String)
    case disconnected(String)
    case responseTimeout
    case responseStreamEnded
    case responseOverflow
    case unexpectedResult(String)

    public var errorDescription: String? {
        switch self {
        case .operationAlreadyActive:
            "A Screen firmware transfer is already active."
        case .operationNotActive:
            "There is no active Screen firmware transfer."
        case .transferNotPrepared:
            "The Screen firmware transfer has not reached activation."
        case .activationEndAlreadyAttempted:
            "Screen firmware activation END was already attempted."
        case .invalidLocalPayloadCap(let value):
            "The local Screen firmware payload cap must be positive, got \(value)."
        case .invalidResponseTimeout:
            "The Screen firmware response timeout must be positive."
        case .invalidImageSize(let value):
            "The Screen firmware image size is invalid: \(value) bytes."
        case .imageSizeMismatch(let metadata, let contents):
            "Firmware metadata declares \(metadata) bytes but the inspected artifact contains \(contents)."
        case .invalidDigest:
            "The inspected firmware SHA-256 is not a 32-byte hexadecimal digest."
        case .imageDigestMismatch:
            "The inspected firmware contents no longer match their SHA-256 metadata."
        case .unsupportedDevice:
            "Screen does not offer firmware installation on the maintenance address."
        case .invalidAcknowledgement(let detail):
            "Screen returned a mismatched maintenance acknowledgement: \(detail)."
        case .incompleteTransferStatus(let written, let expected, let active, let finished, let partition):
            "Screen transfer status is inconsistent: written=\(written), expected=\(expected), active=\(active), finished=\(finished), partition=\(partition)."
        case .invalidDoneEvidence(let partition, let byteCount):
            "Screen completion evidence is inconsistent: partition=\(partition), bytes=\(byteCount)."
        case .deviceRejected(let detail):
            "Screen rejected a maintenance request: \(detail)"
        case .disconnected(let reason):
            "Screen disconnected during firmware transfer: \(reason)"
        case .responseTimeout:
            "Screen did not respond before the firmware transfer deadline."
        case .responseStreamEnded:
            "Screen firmware response stream ended unexpectedly."
        case .responseOverflow:
            "Screen firmware responses exceeded the bounded pending mailbox."
        case .unexpectedResult(let detail):
            "Screen answered a maintenance request with an unexpected result: \(detail)."
        }
    }
}
