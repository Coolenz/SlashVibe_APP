import CryptoKit
import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeDeviceClient
@testable import SlashVibeDeviceProtocols

@Suite
struct ScreenFirmwareMaintenanceTransferTests {
    /// The chunk length is the smaller of the device limit and the local limit; BEGIN carries the image length and a 32-byte digest, and data is sent in chunk order.
    @Test(arguments: [
        (deviceCap: 512, localCap: 700, expectedChunkSizes: [512, 512, 76]),
        (deviceCap: 512, localCap: 300, expectedChunkSizes: [300, 300, 300, 200]),
        (deviceCap: 256, localCap: 512, expectedChunkSizes: [256, 256, 256, 256, 76]),
    ])
    func negotiatesChunkLimitAndUsesInspectedArtifactContents(
        deviceCap: Int, localCap: Int, expectedChunkSizes: [Int]
    ) async throws {
        let contents = Data((0..<1100).map { UInt8($0 % 251) })
        let artifact = firmwareArtifact(contents: contents)
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(blockLength: UInt16(deviceCap)))
        session.responder = { request, _ in script.respond(to: request) }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session,
            configuration: .init(localPayloadCap: localCap, responseTimeout: .seconds(1))
        )

        let prepared = try await transfer.prepare(image: artifact) { _ in }

        // Before the transfer starts, clear any leftover receive session: there is an ABORT after the capability query and before BEGIN.
        #expect(session.operations == [.capabilities, .screenAbort, .screenBegin]
            + expectedChunkSizes.map { _ in .screenData } + [.screenStatus])
        let begin = try #require(session.requests.first { $0.operation == .screenBegin })
        #expect(begin.argument == UInt32(contents.count))
        #expect(begin.payload == Data(SHA256.hash(data: artifact.contents)))
        let dataRequests = session.requests.filter { $0.operation == .screenData }
        #expect(dataRequests.map { $0.payload.count } == expectedChunkSizes)
        #expect(dataRequests.map { Int($0.argument) } == [0] + expectedChunkSizes.dropLast().scan)
        #expect(Data(dataRequests.flatMap(\.payload)) == contents)
        #expect(script.receivedImage == contents)
        #expect(prepared == ScreenFirmwarePreparedTransfer(
            targetPartition: "ota_1",
            progress: .init(completedByteCount: contents.count, totalByteCount: contents.count)
        ))
        // Request numbers increase one by one starting from 1.
        #expect(session.requests.map(\.sequence) == Array(1...UInt16(session.requests.count)))

        await transfer.release()
        #expect(session.releaseCount == 1)
    }

    /// A disconnect, rejection or wrong ACK at every boundary stops the transfer, and END is sent at most once.
    /// A lost DATA reply recovers via STATUS: here every DATA chunk gets no reply, verifying failure once the 6 recovery windows are used up.
    @Test(arguments: ["capabilities", "begin", "first", "middle", "last", "status", "end"],
          ["timeout", "disconnect", "reject", "wrongAck"])
    func faultsAtEveryAppTransferBoundaryStopWithoutReplay(point: String, failure: String) async throws {
        let artifact = firmwareArtifact(contents: Data(repeating: 0x44, count: 7))
        let kind: ScreenOTADeviceScript.FailureKind = switch failure {
        case "timeout": .silent(applied: false)
        case "disconnect": .disconnect
        case "reject": .reject
        default: .wrongAcknowledgement
        }
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(
            blockLength: 1,
            faults: [.init(operation: Self.operation(point), occurrence: Self.occurrence(point, failure), kind: kind)]))
        session.responder = { request, _ in script.respond(to: request) }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .milliseconds(50)))

        if point == "end" {
            _ = try await transfer.prepare(image: artifact) { _ in }
            await #expect(throws: (any Error).self) { try await transfer.sendActivationEnd() }
            await #expect(throws: ScreenFirmwareMaintenanceTransferError.activationEndAlreadyAttempted) {
                try await transfer.sendActivationEnd()
            }
        } else {
            await #expect(throws: (any Error).self) { try await transfer.prepare(image: artifact) { _ in } }
            await #expect(throws: ScreenFirmwareMaintenanceTransferError.transferNotPrepared) {
                try await transfer.sendActivationEnd()
            }
        }

        let operations = session.operations
        #expect(operations.last == Self.operation(point))
        #expect(operations.first == .capabilities)
        #expect(operations.filter { $0 == .screenEnd }.count == (point == "end" ? 1 : 0))
        if failure == "timeout" && Self.operation(point) == .screenData {
            #expect(operations.filter { $0 == .screenData }.count == 7)
            #expect(operations.filter { $0 == .screenStatus }.count == 6)
        } else {
            // STATUS appears after the data is sent; at the END point the transfer has already finished, so there is one as well.
            #expect(operations.filter { $0 == .screenStatus }.count == (["status", "end"].contains(point) ? 1 : 0))
            #expect(session.requestCount(of: Self.operation(point)) == Self.occurrence(point, failure) ?? 1)
        }
        await transfer.release()
        await transfer.release()
        #expect(session.releaseCount == 1)
    }

    /// When a DATA reply is lost, ask STATUS first: the device has written to the end of the chunk and only the ACK was lost, so send the next chunk.
    @Test
    func lostAcknowledgementIsRecoveredThroughStatusWithoutResending() async throws {
        let contents = Data((0..<1100).map { UInt8($0 % 251) })
        let artifact = firmwareArtifact(contents: contents)
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(
            faults: [.init(operation: .screenData, occurrence: 2, kind: .silent(applied: true))]))
        session.responder = { request, _ in script.respond(to: request) }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .milliseconds(50)))

        let prepared = try await transfer.prepare(image: artifact) { _ in }

        #expect(session.operations == [.capabilities, .screenAbort, .screenBegin,
            .screenData, .screenData, .screenStatus, .screenData, .screenStatus])
        #expect(script.receivedImage == contents)
        #expect(prepared.progress.completedByteCount == contents.count)
        await transfer.release()
    }

    /// STATUS stays at the start of the chunk, meaning the chunk did not arrive; resend this chunk.
    @Test
    func lostBlockIsResentAfterStatusShowsTheOldOffset() async throws {
        let contents = Data((0..<1100).map { UInt8($0 % 251) })
        let artifact = firmwareArtifact(contents: contents)
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(
            faults: [.init(operation: .screenData, occurrence: 2, kind: .silent(applied: false))]))
        session.responder = { request, _ in script.respond(to: request) }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .milliseconds(50)))

        let recorder = TransferProgressRecorder()
        _ = try await transfer.prepare(image: artifact) { recorder.append($0) }

        #expect(session.operations == [.capabilities, .screenAbort, .screenBegin,
            .screenData, .screenData, .screenStatus, .screenData, .screenData, .screenStatus])
        #expect(session.requests.filter { $0.operation == .screenData }.map(\.argument) == [0, 512, 512, 1024])
        #expect(script.receivedImage == contents)
        #expect(recorder.values.map(\.completedByteCount) == [512, 1024, 1100])
        await transfer.release()
    }

    @Test(arguments: [("offset is neither the chunk start nor the chunk end", UInt32(600), true), ("receive transaction no longer exists", UInt32(0), false)])
    func recoveryFailsWhenStatusDoesNotExplainTheLostReply(
        _ label: String, written: UInt32, active: Bool
    ) async throws {
        let artifact = firmwareArtifact(contents: Data(repeating: 0x44, count: 1100))
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(
            faults: [.init(operation: .screenData, occurrence: 2, kind: .silent(applied: false))]))
        session.responder = { request, _ in
            guard request.operation == .screenStatus else { return script.respond(to: request) }
            return [.result(.screenStatus(for: request, active: active, written: written, expected: 1100))]
        }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .milliseconds(50)))

        await #expect(throws: ScreenFirmwareMaintenanceTransferError.incompleteTransferStatus(
            written: Int(written), expected: 1100, active: active, finished: false, partition: "ota_1"
        ), "\(label)") {
            try await transfer.prepare(image: artifact) { _ in }
        }
        #expect(session.operations.last == .screenStatus)
        await transfer.release()
    }

    @Test
    func ignoresStaleResultsButRejectsCurrentMismatchedFields() async throws {
        let artifact = firmwareArtifact(contents: Data(repeating: 0x5A, count: 32))
        let session = MaintenanceSessionDouble()
        session.responder = { request, _ in
            switch request.operation {
            case .capabilities:
                return [
                    // Late old reply: the sequence number does not match, so it cannot end this exchange.
                    .result(USBMaintenanceResult(operation: .capabilities, sequence: 65535,
                        detail: .capabilities(.init(maximumBlockLength: 512, flags: 0x63, screenLayout: nil)))),
                    .result(.capabilities(for: request, flags: 0xe3, screenLayout: migratedScreenLayout)),
                ]
            case .screenAbort:
                return [.result(.acknowledgement(for: request, argument: 0, acceptedLength: 0))]
            case .screenBegin:
                return [.result(.acknowledgement(for: request, argument: request.argument, acceptedLength: 31))]
            default:
                Issue.record("Unexpected request \(request.operation)")
                return []
            }
        }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .seconds(1)))

        await #expect(throws: ScreenFirmwareMaintenanceTransferError.invalidAcknowledgement(
            "payload length 31 does not match 32"
        )) {
            try await transfer.prepare(image: artifact) { _ in }
        }
        await transfer.release()
        #expect(session.releaseCount == 1)
    }

    @Test
    func disconnectIsTerminalAndLateReconnectCannotResumeTransfer() async throws {
        let artifact = firmwareArtifact(contents: Data(repeating: 0x01, count: 20))
        let session = MaintenanceSessionDouble()
        session.responder = { request, _ in
            switch request.operation {
            case .capabilities:
                return [.result(.capabilities(for: request, flags: 0xe3, screenLayout: migratedScreenLayout))]
            case .screenBegin:
                return [
                    .disconnected(reason: "USB removed"),
                    .connected(path: "/dev/test-reconnected"),
                    .result(.acknowledgement(for: request, argument: request.argument)),
                ]
            case .screenAbort:
                return [.result(.acknowledgement(for: request, argument: 0, acceptedLength: 0))]
            default:
                Issue.record("Unexpected request \(request.operation)")
                return []
            }
        }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .seconds(1)))

        await #expect(throws: ScreenFirmwareMaintenanceTransferError.disconnected("USB removed")) {
            try await transfer.prepare(image: artifact) { _ in }
        }
        #expect(session.operations == [.capabilities, .screenAbort, .screenBegin])
        await transfer.release()
    }

    @Test
    func activationEndIsWrittenOnceAndAcceptsDoneBeforeAcknowledgement() async throws {
        let artifact = firmwareArtifact(contents: Data(repeating: 0x33, count: 24))
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(doneBeforeEndAcknowledgement: true))
        session.responder = { request, _ in script.respond(to: request) }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .seconds(1)))

        _ = try await transfer.prepare(image: artifact) { _ in }
        try await transfer.sendActivationEnd()
        await #expect(throws: ScreenFirmwareMaintenanceTransferError.activationEndAlreadyAttempted) {
            try await transfer.sendActivationEnd()
        }

        #expect(session.operations.filter { $0 == .screenEnd }.count == 1)
        await transfer.release()

        // END must not be sent when the data is finished but the device state is not complete.
        let incompleteArtifact = firmwareArtifact(contents: Data(repeating: 0xA5, count: 20))
        let incompleteSession = MaintenanceSessionDouble()
        let incompleteScript = ScreenOTADeviceScript(.init(statusWritten: 19))
        incompleteSession.responder = { request, _ in incompleteScript.respond(to: request) }
        let incompleteTransfer = ScreenFirmwareMaintenanceTransfer(
            provider: incompleteSession, configuration: .init(responseTimeout: .seconds(1)))
        await #expect(throws: ScreenFirmwareMaintenanceTransferError.incompleteTransferStatus(
            written: 19, expected: 20, active: true, finished: false, partition: "ota_1"
        )) {
            try await incompleteTransfer.prepare(image: incompleteArtifact) { _ in }
        }
        #expect(!incompleteSession.operations.contains(.screenEnd))
        await incompleteTransfer.release()
    }

    /// When the END receipt is unclear, keep the "already attempted" state: no resend, and the second call is rejected directly.
    @Test
    func uncertainActivationEndTimesOutWithoutReplay() async throws {
        let artifact = firmwareArtifact(contents: Data(repeating: 0x44, count: 24))
        let session = MaintenanceSessionDouble()
        let script = ScreenOTADeviceScript(.init(suppressEndResponses: true))
        session.responder = { request, _ in script.respond(to: request) }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .milliseconds(50)))

        _ = try await transfer.prepare(image: artifact) { _ in }
        await #expect(throws: ScreenFirmwareMaintenanceTransferError.responseTimeout) {
            try await transfer.sendActivationEnd()
        }
        await #expect(throws: ScreenFirmwareMaintenanceTransferError.activationEndAlreadyAttempted) {
            try await transfer.sendActivationEnd()
        }

        #expect(session.operations.filter { $0 == .screenEnd }.count == 1)
        await transfer.release()
        #expect(session.releaseCount == 1)
    }

    @Test(arguments: [
        ("missing Screen OTA bit", UInt16(0x62), UInt16(512), false, nil as USBMaintenanceScreenLayout?),
        ("zero chunk limit", UInt16(0x63), UInt16(0), false, nil),
        ("chunk limit exceeds 512", UInt16(0x63), UInt16(513), false, nil),
        ("missing layout", UInt16(0x63), UInt16(512), true, nil),
        ("legacy V6 layout", UInt16(0xe3), UInt16(512), true, USBMaintenanceScreenLayout(
            appSlotByteCount: 0x300000,
            layoutSHA256: "c689c2bb91d1bd2692503275fdc3a7eb9c0dba9a3af864ac8dd4354367905bba",
            profile: ScreenFirmwareLayout.profile)),
        ("previous 6 MiB layout", UInt16(0x81), UInt16(512), true, USBMaintenanceScreenLayout(
            appSlotByteCount: 0x600000,
            layoutSHA256: "6cf0e014d76a6df89128436d8df35a65940df11948688354d5ef2c8104c398a7",
            profile: ScreenFirmwareLayout.profile)),
    ])
    func unusableCapabilitiesStopBeforeTheStaleSessionAbort(
        _ label: String, flags: UInt16, blockLength: UInt16, requiresMigration: Bool,
        layout: USBMaintenanceScreenLayout?
    ) async throws {
        let session = MaintenanceSessionDouble()
        session.responder = { request, _ in
            return [.result(.capabilities(for: request, flags: flags, blockLength: blockLength, screenLayout: layout))]
        }
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .milliseconds(50)))
        let image = firmwareArtifact(contents: Data(repeating: 1, count: 16))

        if requiresMigration {
            await #expect(throws: ScreenFirmwareLayoutError.deviceRequiresROMMigration, "\(label)") {
                try await transfer.prepare(image: image) { _ in }
            }
        } else {
            await #expect(throws: ScreenFirmwareMaintenanceTransferError.unsupportedDevice, "\(label)") {
                try await transfer.prepare(image: image) { _ in }
            }
        }
        #expect(session.operations == [.capabilities])
        #expect(session.requests.first?.argument == 1)
        await transfer.release()
    }

    @Test(arguments: [0, -1])
    func invalidLocalCapIsRejectedBeforeAcquiringMaintenance(localCap: Int) async throws {
        let session = MaintenanceSessionDouble()
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(localPayloadCap: localCap))

        await #expect(throws: ScreenFirmwareMaintenanceTransferError.invalidLocalPayloadCap(localCap)) {
            try await transfer.prepare(
                image: firmwareArtifact(contents: Data(repeating: 1, count: 16))) { _ in }
        }
        #expect(session.acquireCount == 0)
    }

    @Test
    func invalidTimeoutIsRejectedBeforeAcquiringMaintenance() async throws {
        let session = MaintenanceSessionDouble()
        let transfer = ScreenFirmwareMaintenanceTransfer(
            provider: session, configuration: .init(responseTimeout: .zero))

        await #expect(throws: ScreenFirmwareMaintenanceTransferError.invalidResponseTimeout) {
            try await transfer.prepare(
                image: firmwareArtifact(contents: Data(repeating: 1, count: 16))) { _ in }
        }
        #expect(session.acquireCount == 0)
    }

    @Test
    func mutatedArtifactDigestIsRejectedBeforeAcquiringMaintenance() async throws {
        let session = MaintenanceSessionDouble()
        let original = firmwareArtifact(contents: Data(repeating: 1, count: 16))
        let mutated = ScreenFirmwareImageArtifact(
            metadata: original.metadata,
            contents: Data(repeating: 2, count: 16)
        )
        let transfer = ScreenFirmwareMaintenanceTransfer(provider: session)

        await #expect(throws: ScreenFirmwareMaintenanceTransferError.imageDigestMismatch) {
            try await transfer.prepare(image: mutated) { _ in }
        }
        #expect(session.acquireCount == 0)
    }

    private static func operation(_ point: String) -> USBMaintenanceOperation {
        switch point {
        case "capabilities": .capabilities
        case "begin": .screenBegin
        case "first", "middle", "last": .screenData
        case "status": .screenStatus
        default: .screenEnd
        }
    }

    /// 7 single-byte chunks: first is chunk 1, middle is chunk 4, last is chunk 7. nil means every occurrence of that operation.
    private static func occurrence(_ point: String, _ failure: String) -> Int? {
        if failure == "timeout" && operation(point) == .screenData { return nil }
        switch point {
        case "first": return 1
        case "middle": return 4
        case "last": return 7
        default: return nil
        }
    }
}

private func firmwareArtifact(contents: Data) -> ScreenFirmwareImageArtifact {
    ScreenFirmwareImageArtifact(
        metadata: ScreenFirmwareImageMetadata(
            url: URL(fileURLWithPath: "/path/that/must/not/be/reopened.bin"),
            displayName: "screen.bin",
            projectName: "slashvibe_screen",
            version: "2.4.1",
            buildDate: "Aug 13 2026 20:00:00",
            byteCount: contents.count,
            sha256: SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined(),
            layoutSHA256: ScreenFirmwareLayout.sha256
        ),
        contents: contents
    )
}

private final class TransferProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ScreenFirmwareTransferProgress] = []

    var values: [ScreenFirmwareTransferProgress] { lock.withLock { stored } }

    func append(_ progress: ScreenFirmwareTransferProgress) {
        lock.withLock { stored.append(progress) }
    }
}

extension Array where Element == Int {
    /// Start offset for each chunk length: [512, 512, 76] → [512, 1024, 1100].
    var scan: [Element] {
        var offset = 0
        return map { length in offset += length; return offset }
    }
}
