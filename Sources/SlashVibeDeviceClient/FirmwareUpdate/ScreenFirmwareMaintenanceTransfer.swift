import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct ScreenFirmwareMaintenanceTransferConfiguration: Sendable, Equatable {
    public let localPayloadCap: Int
    public let responseTimeout: Duration

    public init(
        localPayloadCap: Int = 512,
        responseTimeout: Duration = .seconds(10)
    ) {
        self.localPayloadCap = localPayloadCap
        self.responseTimeout = responseTimeout
    }
}

/// Host driver for P4 application and UI resource upgrade, sending and receiving maintenance frames on address 5.
/// For requests and replies see `usb-pw-hdlc-v1/wire.md`; the STATUS check after a lost DATA reply matches the firmware repo's `scripts/send_usb_ota.py`.
public actor ScreenFirmwareMaintenanceTransfer: ScreenFirmwareBundleTransferPort {
    /// Total recovery windows allowed for lost DATA replies within one install.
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
        try await prepareTransfer(image: image, assets: nil, original: nil, beforeBegin: nil, progress: progress)
    }

    public func prepareBundle(
        image: ScreenFirmwareImageArtifact,
        assets: ScreenUIAssetArtifact,
        original: ScreenFirmwareDeviceObservation,
        beforeBegin: @escaping @Sendable (String, ScreenFirmwareBundleActivation) async throws -> ScreenFirmwareActivationRecord,
        progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void
    ) async throws -> ScreenFirmwarePreparedTransfer {
        try await prepareTransfer(image: image, assets: assets, original: original,
                                  beforeBegin: beforeBegin, progress: progress)
    }

    private func prepareTransfer(
        image: ScreenFirmwareImageArtifact,
        assets: ScreenUIAssetArtifact?,
        original: ScreenFirmwareDeviceObservation?,
        beforeBegin: (@Sendable (String, ScreenFirmwareBundleActivation) async throws -> ScreenFirmwareActivationRecord)?,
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
              image.contents.count <= Int(UInt32.max) else {
            throw ScreenFirmwareMaintenanceTransferError.invalidImageSize(image.contents.count)
        }
        guard image.contents.count == image.metadata.byteCount else {
            throw ScreenFirmwareMaintenanceTransferError.imageSizeMismatch(
                metadata: image.metadata.byteCount,
                contents: image.contents.count
            )
        }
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
        let chunkSize = min(Int(capabilities.maximumBlockLength), configuration.localPayloadCap)
        // The previous session may still be hanging on the device (the App crashed mid-transfer, the device was not powered off). ABORT is idempotent,
        // and with no session the device likewise replies ACK; clear it first so the new BEGIN is not rejected.
        try await abortStaleSession()

        var activationRecord: ScreenFirmwareActivationRecord?
        let resourceBytes = assets?.contents.count ?? 0
        let totalBytes = image.contents.count + resourceBytes
        if let assets {
            // The resource BEGIN descriptor is exactly 192 bytes, so the chunk length cap must be able to fit it.
            guard let layout = capabilities.resources, layout.isSupported,
                  capabilities.maximumBlockLength >= 192,
                  let original, let originalELF = original.elfSHA256,
                  ScreenDebugLineParser.validDigest(originalELF) != nil,
                  original.health?.state == "valid", original.health?.pendingVerify == false,
                  let appELF = image.metadata.elfSHA256, let beforeBegin else {
                throw ScreenUIAssetError.unsupportedDevice
            }
            let bundlePayload = try ScreenUIResourceBundleCodec.beginPayload(image: image, assets: assets,
                                                                              profile: layout.profile)
            let before = try await exchangeResourceStatus()
            let target = original.runningPartition == "ota_0" ? "ota_1" : "ota_0"
            let targetAssets = target == "ota_1" ? "ui_assets_1" : "ui_assets_0"
            guard ["ota_0", "ota_1"].contains(original.runningPartition),
                  original.runningPartition == original.configuredPartition,
                  Self.partitionLabel(before.runningSlot) == original.runningPartition,
                  Self.partitionLabel(before.configuredSlot) == original.configuredPartition,
                  Self.partitionLabel(before.targetSlot) == target,
                  [USBResourceTransactionStatus.idleState, USBResourceTransactionStatus.failedState,
                   USBResourceTransactionStatus.abortedState].contains(before.state) else {
                throw ScreenUIAssetError.inconsistentDevice("inactive resource target or current state")
            }
            let bundleID = ScreenUIResourceBundleCodec.identity(resourceBytes: resourceBytes, payload: bundlePayload)
            let bundle = ScreenFirmwareBundleActivation(bundleID: bundleID, resources: assets.metadata,
                targetAssetsPartition: targetAssets, originalRunningPartition: original.runningPartition,
                originalConfiguredPartition: original.configuredPartition, originalELFSHA256: originalELF,
                appELFSHA256: appELF, hardwareProfile: layout.profile)
            // Durable journal admission is owned by Application and precedes the first BEGIN.
            activationRecord = try await beforeBegin(target, bundle)
            try await exchangeAcknowledgement(.resourceBegin, argument: UInt32(resourceBytes), payload: bundlePayload)
            var offset = 0
            while offset < resourceBytes {
                let end = min(offset + min(chunkSize, USBMaintenanceRequest.maximumPayloadLength), resourceBytes)
                try await exchangeAcknowledgement(.resourceData, argument: UInt32(offset),
                                                  payload: assets.contents.subdata(in: offset..<end))
                offset = end
                await progress(.init(completedByteCount: offset, totalByteCount: totalBytes))
            }
            try await exchangeAcknowledgement(.resourceEnd, acknowledgementArgument: UInt32(resourceBytes))
            let verified = try await exchangeSettledResourceStatus()
            let bundleDigest = try ScreenUIResourceBundleCodec.digest(bundleID)
            guard verified.state == USBResourceTransactionStatus.verifiedState,
                  verified.accepted == UInt32(resourceBytes),
                  verified.durable == UInt32(resourceBytes),
                  verified.expected == UInt32(resourceBytes),
                  Self.partitionLabel(verified.runningSlot) == original.runningPartition,
                  Self.partitionLabel(verified.configuredSlot) == original.configuredPartition,
                  Self.partitionLabel(verified.targetSlot) == target,
                  verified.bundleID == bundleDigest else {
                throw ScreenUIAssetError.inconsistentDevice("resource verification did not match the bundle")
            }
        }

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
                completedByteCount: resourceBytes + offset,
                totalByteCount: totalBytes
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
        if let activationRecord, status.partition != activationRecord.targetPartition {
            throw ScreenUIAssetError.inconsistentDevice("App target differs from the resource pair")
        }

        let transferProgress = ScreenFirmwareTransferProgress(
            completedByteCount: totalBytes,
            totalByteCount: totalBytes
        )
        preparedState = PreparedState(
            targetPartition: status.partition,
            imageByteCount: image.contents.count,
            endAttempted: false
        )
        return ScreenFirmwarePreparedTransfer(
            targetPartition: status.partition,
            progress: transferProgress,
            activationRecord: activationRecord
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
        let result = try await exchange(try makeRequest(.capabilities))
        switch result.detail {
        case .capabilities(let capabilities):
            guard capabilities.supportsScreenOTA,
                  (1...USBMaintenanceRequest.maximumPayloadLength).contains(Int(capabilities.maximumBlockLength)) else {
                throw ScreenFirmwareMaintenanceTransferError.unsupportedDevice
            }
            return capabilities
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

    private func exchangeResourceStatus() async throws -> USBResourceTransactionStatus {
        let result = try await exchange(try makeRequest(.resourceStatus))
        switch result.detail {
        case .resources(let status):
            return status
        case .rejected:
            throw deviceRejection(result)
        default:
            throw unexpectedResult(result)
        }
    }

    /// When END's ACK comes back the device may still be verifying resources; re-read to the terminal state within the deadline.
    private func exchangeSettledResourceStatus() async throws -> USBResourceTransactionStatus {
        let deadline = responseDeadline()
        while true {
            let status = try await exchangeResourceStatus()
            guard status.state == USBResourceTransactionStatus.verifyingState else { return status }
            guard ContinuousClock.now < deadline else {
                throw ScreenFirmwareMaintenanceTransferError.responseTimeout
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func exchangeAcknowledgement(
        _ operation: USBMaintenanceOperation,
        argument: UInt32 = 0,
        payload: Data = Data(),
        acknowledgementArgument: UInt32? = nil
    ) async throws {
        let request = try makeRequest(operation, argument: argument, payload: payload)
        let result = try await exchange(request)
        switch result.detail {
        case .acknowledgement(let receivedArgument, let receivedLength):
            try validateAcknowledgement(
                argument: acknowledgementArgument ?? argument,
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

    /// Partition label for the app slot number. Factory partitions and unknown slots have no installable partition.
    private static func partitionLabel(_ slot: UInt8) -> String? {
        slot <= 1 ? "ota_\(slot)" : nil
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
