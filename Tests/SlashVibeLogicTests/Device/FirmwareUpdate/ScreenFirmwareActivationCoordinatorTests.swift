import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing

@Suite
struct ScreenFirmwareActivationCoordinatorTests {
    @Test
    func reservesBeforeSendingEndAndNeverAuthorizesASecondEnd() async throws {
        let trace = ActivationTrace()
        let journal = ActivationJournalDouble(trace: trace)
        let sender = ActivationEndSenderDouble(trace: trace)
        let operationID = UUID(uuidString: "E7047354-BFC1-47A9-913B-B27F78CA5785")!
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: sender,
            now: { Date(timeIntervalSince1970: 100) },
            makeOperationID: { operationID }
        )

        let record = try await coordinator.sendActivationEndOnce(
            image: firmwareMetadata(),
            targetPartition: "ota_1"
        )

        #expect(record.operationID == operationID)
        #expect(await trace.values() == ["journal:reserve", "end"])
        #expect(await sender.sendCount() == 1)
        await #expect(throws: ScreenFirmwareActivationError.pendingActivationRequiresReconciliation(
            operationID
        )) {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }
        #expect(await sender.sendCount() == 1)
    }

    @Test
    func sendFailureLeavesJournalAndBlocksReplay() async throws {
        let journal = ActivationJournalDouble()
        let sender = ActivationEndSenderDouble(error: ActivationTestError.sendFailed)
        let operationID = UUID(uuidString: "0801CA7C-4117-46DE-AB80-E46AAC29941D")!
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: sender,
            makeOperationID: { operationID }
        )

        await #expect(throws: ScreenFirmwareActivationError.activationOutcomeUnknown(
            "The Screen did not confirm the firmware commit (operation \(operationID.uuidString)); the result is checked automatically on the next connection."
        )) {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }

        let pending = try #require(await journal.current())
        #expect(await coordinator.status() == .outcomeUnknown(pending))
        await #expect(throws: ScreenFirmwareActivationError.pendingActivationRequiresReconciliation(
            pending.operationID
        )) {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }
        #expect(await sender.sendCount() == 1)
    }

    @Test
    func restartedCoordinatorRecoversJournalAndBlocksNewInstall() async throws {
        let journal = ActivationJournalDouble(record: activationRecord())
        let sender = ActivationEndSenderDouble()
        let restarted = ScreenFirmwareActivationCoordinator(journal: journal, endSender: sender)

        #expect(await restarted.status() == .outcomeUnknown(activationRecord()))
        #expect((await restarted.status()).blocksInstallation)
        #expect((await restarted.status()).blocksImageSelection)
        await #expect(throws: ScreenFirmwareActivationError.pendingActivationRequiresReconciliation(
            activationRecord().operationID
        )) {
            try await restarted.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_0"
            )
        }
        #expect(await sender.sendCount() == 0)
    }

    @Test(arguments: [
        (ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: activationRecord().imageProjectName,
            version: "2.4.0",
            runningPartition: "ota_0",
            configuredPartition: "ota_0",
            health: .init(
                state: "valid",
                pendingVerify: false,
                recovered: true,
                lastInvalidPartition: "ota_1"
            )
        ), "bootloader"),
        (ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_recovery",
            version: "0.1.0",
            runningPartition: "factory",
            configuredPartition: "factory",
            health: .init(
                state: "factory",
                pendingVerify: false,
                recovered: true,
                lastInvalidPartition: "ota_1"
            )
        ), "factoryRecovery"),
    ])
    func deviceObservationControlsWhetherTheJournalIsCleared(
        observation: ScreenFirmwareDeviceObservation, label: String
    ) async throws {
        let record = activationRecord()
        let journal = ActivationJournalDouble(record: record)
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: ActivationEndSenderDouble(),
            currentScreenEndpoint: {
                readyScreenEndpoint(status: label == "factoryRecovery" ? .degraded : .ready)
            }
        )

        if label == "factoryRecovery" {
            await #expect(throws: ScreenFirmwareActivationError.reconciliationInconclusive([
                ScreenFirmwareLayoutError.deviceRequiresROMMigration.localizedDescription
            ])) {
                try await coordinator.reconcile(observation: observation)
            }
            #expect(await journal.current() == record)
            #expect(await coordinator.status() == .outcomeUnknown(record))
            return
        }

        await #expect(throws: ScreenFirmwareActivationError.activationRolledBack(
            targetPartition: record.targetPartition
        )) {
            try await coordinator.reconcile(observation: observation)
        }
        #expect(await journal.current() == nil)
        #expect(await coordinator.status() == .clear)
    }

    @Test
    func pendingVerificationKeepsJournalForTheNextObservation() async throws {
        let record = activationRecord()
        let journal = ActivationJournalDouble(record: record)
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: ActivationEndSenderDouble(),
            currentScreenEndpoint: { readyScreenEndpoint() }
        )
        let observation = ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_screen",
            version: "2.4.1",
            runningPartition: record.targetPartition,
            configuredPartition: record.targetPartition,
            health: .init(state: "valid", pendingVerify: true)
        )

        await #expect(throws: ScreenFirmwareActivationError.self) {
            try await coordinator.reconcile(observation: observation)
        }
        #expect(await journal.current() == record)
        #expect((await coordinator.status()).blocksInstallation)
    }

    @Test
    func committedInstallWaitsForRestartAndKeepsJournal() async throws {
        let record = activationRecord()
        let journal = ActivationJournalDouble(record: record)
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: ActivationEndSenderDouble(),
            currentScreenEndpoint: { readyScreenEndpoint() }
        )
        let observation = ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_screen",
            version: "2.4.0",
            runningPartition: "ota_0",
            configuredPartition: record.targetPartition,
            health: .init(state: "valid", pendingVerify: false)
        )

        await #expect(throws: ScreenFirmwareActivationError.activationAwaitingRestart(
            targetPartition: record.targetPartition
        )) {
            try await coordinator.reconcile(observation: observation)
        }
        #expect(await journal.current() == record)
    }

    @Test(arguments: [
        ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_screen",
            version: "2.4.0",
            runningPartition: "ota_1",
            configuredPartition: "ota_1",
            health: .init(state: "valid", pendingVerify: false)
        ),
        ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_screen",
            version: "2.4.1",
            runningPartition: "ota_1",
            configuredPartition: "ota_0",
            health: .init(state: "valid", pendingVerify: false)
        ),
        ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_screen",
            version: "2.4.1",
            runningPartition: "ota_1",
            configuredPartition: "ota_1",
            health: nil
        ),
        ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "slashvibe_screen",
            version: "2.4.1",
            runningPartition: "ota_1",
            configuredPartition: "ota_1",
            health: .init(state: "invalid", pendingVerify: false)
        ),
        ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: nil,
            version: "2.4.1",
            runningPartition: "ota_1",
            configuredPartition: "ota_1",
            health: .init(state: "valid", pendingVerify: false)
        ),
        ScreenFirmwareDeviceObservation(
            bindingGeneration: testBindingGeneration,
            applicationName: "another_screen",
            version: "2.4.0",
            runningPartition: "ota_0",
            configuredPartition: "ota_0",
            health: .init(
                state: "valid",
                pendingVerify: false,
                recovered: true,
                lastInvalidPartition: "ota_1"
            )
        ),
    ])
    func targetSlotEvidenceMismatchResolvesAsNotApplied(
        observation: ScreenFirmwareDeviceObservation
    ) async throws {
        let record = activationRecord()
        let journal = ActivationJournalDouble(record: record)
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: ActivationEndSenderDouble(),
            currentScreenEndpoint: { readyScreenEndpoint() }
        )

        await #expect(throws: ScreenFirmwareActivationError.self) {
            try await coordinator.reconcile(observation: observation)
        }
        #expect(await journal.current() == nil)
        #expect(!(await coordinator.status()).blocksInstallation)
    }

    @Test
    func wrongOperationCannotResolveNewerFileJournalRecord() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenActivationJournal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("activation.json")
        let journal = ScreenFirmwareActivationJournal(fileURL: fileURL)
        let newer = ScreenFirmwareActivationRecord(
            operationID: UUID(),
            imageSHA256: activationRecord().imageSHA256,
            imageProjectName: activationRecord().imageProjectName,
            imageVersion: "2.4.2",
            imageByteCount: 8192,
            targetPartition: "ota_0",
            createdAt: Date(timeIntervalSince1970: 200)
        )
        #expect(try await journal.reserve(newer) == .reserved)

        #expect(try await journal.resolve(operationID: activationRecord().operationID) == false)
        #expect(try await journal.load() == newer)

        let restarted = ScreenFirmwareActivationJournal(fileURL: fileURL)
        #expect(try await restarted.load() == newer)
        #expect(try await restarted.resolve(operationID: newer.operationID))
        #expect(try await restarted.load() == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test
    func fileJournalSurvivesCoordinatorRestart() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenActivationRestart-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("activation.json")
        let sender = ActivationEndSenderDouble()
        let firstCoordinator = ScreenFirmwareActivationCoordinator(
            journal: ScreenFirmwareActivationJournal(fileURL: fileURL),
            endSender: sender,
            now: { activationRecord().createdAt },
            makeOperationID: { activationRecord().operationID }
        )

        let record = try await firstCoordinator.sendActivationEndOnce(
            image: firmwareMetadata(),
            targetPartition: "ota_1"
        )
        let restartedCoordinator = ScreenFirmwareActivationCoordinator(
            journal: ScreenFirmwareActivationJournal(fileURL: fileURL),
            endSender: ActivationEndSenderDouble()
        )

        #expect(record == activationRecord())
        #expect(await restartedCoordinator.status() == .outcomeUnknown(record))

        // An old operationID cannot release the updated record; after a restart it can still be released by the new operationID.
        let otherDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenActivationJournal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: otherDirectory) }
        let otherURL = otherDirectory.appendingPathComponent("activation.json")
        let journal = ScreenFirmwareActivationJournal(fileURL: otherURL)
        let newer = ScreenFirmwareActivationRecord(
            operationID: UUID(),
            imageSHA256: activationRecord().imageSHA256,
            imageProjectName: activationRecord().imageProjectName,
            imageVersion: "2.4.2",
            imageByteCount: 8192,
            targetPartition: "ota_0",
            createdAt: Date(timeIntervalSince1970: 200)
        )
        #expect(try await journal.reserve(newer) == .reserved)
        #expect(try await journal.resolve(operationID: activationRecord().operationID) == false)
        #expect(try await journal.load() == newer)
        let reopened = ScreenFirmwareActivationJournal(fileURL: otherURL)
        #expect(try await reopened.load() == newer)
        #expect(try await reopened.resolve(operationID: newer.operationID))
        #expect(try await reopened.load() == nil)
        #expect(FileManager.default.fileExists(atPath: otherURL.path))
    }

    @Test
    func unreadableJournalFailsClosedForStatusSelectionAndInstall() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenActivationUnreadable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("activation.json")
        try Data("not-json".utf8).write(to: fileURL)
        let sender = ActivationEndSenderDouble()
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: ScreenFirmwareActivationJournal(fileURL: fileURL),
            endSender: sender
        )

        let status = await coordinator.status()
        guard case .journalUnreadable = status else {
            Issue.record("Expected unreadable activation journal, got \(status)")
            return
        }
        #expect(status.blocksImageSelection)
        #expect(status.blocksInstallation)
        await #expect(throws: ScreenFirmwareActivationError.self) {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }
        #expect(await sender.sendCount() == 0)
    }

    @Test
    func inFlightEndRejectsConcurrentActivationAndReconciliation() async throws {
        let journal = ActivationJournalDouble()
        let sender = BlockingActivationEndSender()
        let coordinator = ScreenFirmwareActivationCoordinator(journal: journal, endSender: sender)
        let firstActivation = Task {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }
        await sender.waitUntilSendStarted()

        await #expect(throws: ScreenFirmwareActivationError.activationAlreadyInProgress) {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }
        await #expect(throws: ScreenFirmwareActivationError.activationAlreadyInProgress) {
            try await coordinator.reconcile(observation: matchingObservation())
        }

        await sender.finishSend()
        _ = try await firstActivation.value
        #expect(await sender.sendCount() == 1)
    }

    @Test
    func journalReserveFailurePreventsEndTransmission() async throws {
        let journal = ActivationJournalDouble(reserveError: ActivationTestError.persistFailed)
        let sender = ActivationEndSenderDouble()
        let coordinator = ScreenFirmwareActivationCoordinator(journal: journal, endSender: sender)

        await #expect(throws: ScreenFirmwareActivationError.self) {
            try await coordinator.sendActivationEndOnce(
                image: firmwareMetadata(),
                targetPartition: "ota_1"
            )
        }

        #expect(await sender.sendCount() == 0)
        #expect(await journal.current() == nil)
    }

    @Test
    func journalResolveFailureKeepsReconciledActivationBlocked() async throws {
        let record = activationRecord()
        let journal = ActivationJournalDouble(
            record: record,
            resolveError: ActivationTestError.clearFailed
        )
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: journal,
            endSender: ActivationEndSenderDouble(),
            currentScreenEndpoint: { readyScreenEndpoint() }
        )

        await #expect(throws: ScreenFirmwareActivationError.self) {
            try await coordinator.reconcile(observation: matchingObservation())
        }

        #expect(await journal.current() == record)
        #expect((await coordinator.status()).blocksInstallation)
    }

    @Test
    func sharedJournalAtomicallyAuthorizesOnlyOneCoordinatorToSendEnd() async {
        let journal = ActivationJournalDouble()
        let sender = ActivationEndSenderDouble()
        let first = ScreenFirmwareActivationCoordinator(journal: journal, endSender: sender)
        let second = ScreenFirmwareActivationCoordinator(journal: journal, endSender: sender)

        async let firstResult = try? first.sendActivationEndOnce(
            image: firmwareMetadata(),
            targetPartition: "ota_1"
        )
        async let secondResult = try? second.sendActivationEndOnce(
            image: firmwareMetadata(),
            targetPartition: "ota_1"
        )
        let results = await [firstResult, secondResult]

        #expect(results.compactMap { $0 }.count == 1)
        #expect(await sender.sendCount() == 1)
        #expect(await journal.current() != nil)
    }

    @Test
    func resolvedTempSyncFailurePreservesPendingJournalAcrossRestart() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenActivationResolveSync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("activation.json")
        let initialJournal = ScreenFirmwareActivationJournal(fileURL: fileURL)
        #expect(try await initialJournal.reserve(activationRecord()) == .reserved)
        let failingJournal = ScreenFirmwareActivationJournal(
            fileURL: fileURL,
            synchronizeFile: { _ in throw ActivationTestError.synchronizeFailed }
        )

        await #expect(throws: ActivationTestError.synchronizeFailed) {
            try await failingJournal.resolve(operationID: activationRecord().operationID)
        }

        let restartedJournal = ScreenFirmwareActivationJournal(fileURL: fileURL)
        #expect(try await restartedJournal.load() == activationRecord())
        let coordinator = ScreenFirmwareActivationCoordinator(
            journal: restartedJournal,
            endSender: ActivationEndSenderDouble()
        )
        #expect(await coordinator.status() == .outcomeUnknown(activationRecord()))
    }
}

actor ActivationTrace {
    private var entries: [String] = []

    func append(_ value: String) { entries.append(value) }
    func values() -> [String] { entries }
}

actor ActivationJournalDouble: ScreenFirmwareActivationJournalStore {
    private var record: ScreenFirmwareActivationRecord?
    private let trace: ActivationTrace?
    private let reserveError: (any Error)?
    private let resolveError: (any Error)?

    init(
        record: ScreenFirmwareActivationRecord? = nil,
        trace: ActivationTrace? = nil,
        reserveError: (any Error)? = nil,
        resolveError: (any Error)? = nil
    ) {
        self.record = record
        self.trace = trace
        self.reserveError = reserveError
        self.resolveError = resolveError
    }

    func load() -> ScreenFirmwareActivationRecord? { record }

    func reserve(
        _ record: ScreenFirmwareActivationRecord
    ) async throws -> ScreenFirmwareActivationReservation {
        if let reserveError { throw reserveError }
        if let existing = self.record { return .existing(existing) }
        self.record = record
        await trace?.append("journal:reserve")
        return .reserved
    }

    func resolve(operationID: UUID) throws -> Bool {
        if let resolveError { throw resolveError }
        guard record?.operationID == operationID else { return false }
        record = nil
        return true
    }

    func current() -> ScreenFirmwareActivationRecord? { record }
}

actor ActivationEndSenderDouble: ScreenFirmwareActivationEndPort {
    private let trace: ActivationTrace?
    private let error: (any Error)?
    private var count = 0

    init(trace: ActivationTrace? = nil, error: (any Error)? = nil) {
        self.trace = trace
        self.error = error
    }

    func sendActivationEnd() async throws {
        count += 1
        await trace?.append("end")
        if let error { throw error }
    }

    func sendCount() -> Int { count }
}

actor BlockingActivationEndSender: ScreenFirmwareActivationEndPort {
    private var continuation: CheckedContinuation<Void, Never>?
    private var count = 0
    private var started = false

    func sendActivationEnd() async {
        count += 1
        started = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilSendStarted() async {
        while !started {
            await Task.yield()
        }
    }

    func finishSend() {
        continuation?.resume()
        continuation = nil
    }

    func sendCount() -> Int { count }
}

enum ActivationTestError: Error {
    case sendFailed
    case persistFailed
    case clearFailed
    case synchronizeFailed
}

private func firmwareMetadata() -> ScreenFirmwareImageMetadata {
    ScreenFirmwareImageMetadata(
        url: URL(fileURLWithPath: "/tmp/slashvibe-screen.bin"),
        displayName: "slashvibe-screen.bin",
        projectName: "slashvibe_screen",
        version: "2.4.1",
        buildDate: "Jul 23 2026 17:22:04",
        byteCount: 4096,
        sha256: String(repeating: "ab", count: 32)
    )
}

private func activationRecord() -> ScreenFirmwareActivationRecord {
    ScreenFirmwareActivationRecord(
        operationID: UUID(uuidString: "77F6C45D-32DD-4FC1-A6F5-54447828F5A4")!,
        imageSHA256: firmwareMetadata().sha256,
        imageProjectName: firmwareMetadata().projectName,
        imageVersion: firmwareMetadata().version,
        imageByteCount: firmwareMetadata().byteCount,
        targetPartition: "ota_1",
        createdAt: Date(timeIntervalSince1970: 100)
    )
}

private func matchingObservation() -> ScreenFirmwareDeviceObservation {
    ScreenFirmwareDeviceObservation(
        bindingGeneration: testBindingGeneration,
        applicationName: "slashvibe_screen",
        version: "2.4.1",
        runningPartition: "ota_1",
        configuredPartition: "ota_1",
        health: .init(state: "valid", pendingVerify: false)
    )
}

private let testBindingGeneration = EndpointBindingGeneration(rawValue: 4)

private func readyScreenEndpoint(
    generation: EndpointBindingGeneration = testBindingGeneration,
    status: DeviceEndpointStatus = .ready
) -> DeviceEndpointSnapshot {
    DeviceEndpointSnapshot(
        descriptor: EndpointDescriptor(
            logicalEndpointID: LogicalEndpointID(rawValue: "primary-screen"),
            role: .screen
        ),
        bindingGeneration: generation,
        status: status
    )
}
