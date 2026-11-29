import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeApplication
@testable import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceClient

@Suite
struct MicFirmwareUpdateTests {
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func endFailedTaskReleasesPeripheralLockWithoutSendingMoreCommands(target: DeviceFirmwareTarget) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble(staysOld: true)
        let journal = MicJournalDouble()
        let pair = makeCoordinator(session: session, journal: journal, timeout: .milliseconds(20))
        await #expect(throws: (any Error).self) { try await pair.device.install(target: target, imageURL: fixture.image) }
        let pending = try #require(await journal.pending)
        let begins = await session.beginCount
        let ends = await session.endCount
        try await pair.device.resetFailedUpdate()
        #expect(await journal.archived == [pending])
        #expect(await journal.pending == nil)
        #expect(await pair.device.snapshot().phase == .idle)
        #expect(await session.beginCount == begins)
        #expect(await session.endCount == ends)
        #expect(try await pair.device.status(target: target).phase == .idle)
    }

    @Test
    func reconcilingWithoutPendingWorkDoesNotCreateAPermanentLock() async throws {
        let pair = makeCoordinator(session: MicSessionDouble(), journal: MicJournalDouble())
        await #expect(throws: (any Error).self) { try await pair.device.reconcile(target: .rx) }
        #expect(await pair.device.snapshot().phase == .failed)
        #expect(await pair.device.snapshot().failure?.requiresReconciliation == false)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], ["begin-offset", "data-chunk"])
    func malformedBeginAndDataResponsesCannotReachEnd(target: DeviceFirmwareTarget, defect: String) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble(responseDefect: defect)
        let journal = MicJournalDouble()
        let pair = makeCoordinator(session: session, journal: journal)
        await #expect(throws: MicFirmwareTransportError.self) { try await pair.device.install(target: target, imageURL: fixture.image) }
        #expect(await session.beginCount == 1)
        #expect(await session.sizes.count == (defect.hasPrefix("begin") ? 0 : 1))
        #expect(await session.endCount == 0)
        #expect(await session.aborts == 1)
        #expect(await session.releases == 1)
        #expect(await journal.pending == nil)
    }

    /// Any "unconfirmed" inside the confirmation window — intermittent transfer faults or an old revision — restarts the timer from the first good reply.
    @Test(arguments: ["timeout", "unavailable", "deviceRejected", "oldRevision"])
    func confirmationWindowRestartsAfterAnyUnconfirmedObservation(mode: String) async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        if mode == "oldRevision" {
            let session = MicSessionDouble(postEndRevisions: [0x01020304, 1, 0x01020304, 0x01020304, 0x01020304])
            let pair = makeCoordinator(session: session, journal: MicJournalDouble(),
                timeout: .seconds(5), stableDuration: .milliseconds(700))
            let result = try await pair.device.install(target: .rx, imageURL: fixture.image)
            #expect(result.phase == .succeeded)
            // one preflight + five confirmation observations
            #expect(await session.queryCount >= 6)
            return
        }
        let error: MicFirmwareTransportError = switch mode {
        case "timeout": .timeout
        case "unavailable": .unavailable("reboot")
        default: .deviceRejected("temporarily unavailable")
        }
        let session = MicSessionDouble(faultError: error, postEndFailureAt: 3)
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(),
            timeout: .seconds(5), stableDuration: .milliseconds(700))
        #expect(try await pair.device.install(target: .rx, imageURL: fixture.image).phase == .succeeded)
        let completedAt = ContinuousClock.now
        let restartedAt = try #require(await session.firstPostGapGoodAt)
        // The entire stable window must follow the first good query after the gap.
        #expect(restartedAt.duration(to: completedAt) >= .milliseconds(700))
        #expect(await session.endCount == 1)
        #expect(await session.aborts == 0)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func cancellationAfterEndPreservesJournalForReadOnlyRecovery(target: DeviceFirmwareTarget) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble()
        let journal = MicJournalDouble()
        let pair = makeCoordinator(session: session, journal: journal, timeout: .seconds(30), stableDuration: .seconds(20))
        let imageURL = fixture.image
        let installation = Task { try await pair.device.install(target: target, imageURL: imageURL) }
        for _ in 0..<200 {
            if await session.endCount == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        installation.cancel()
        await #expect(throws: CancellationError.self) { try await installation.value }
        #expect(await session.endCount == 1)
        #expect(await session.aborts == 0)
        #expect(await session.releases == 1)
        #expect(await journal.pending != nil)
        #expect(await pair.device.snapshot().phase == .outcomeUnknown)
        let freshSession = MicSessionDouble(initialRevision: 0x01020304)
        let restarted = makeCoordinator(session: freshSession, journal: journal)
        #expect(try await restarted.device.reconcile(target: target).phase == .succeeded)
        #expect(await freshSession.endCount == 0)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], ["acquire", "middle", "last"])
    func precommitFaultsStopWritesAndRetryOnlyAfterRecovery(target: DeviceFirmwareTarget, point: String) async throws {
        for error in [MicFirmwareTransportError.timeout, .disconnected("USB removed"), .deviceRejected("flash failure")] {
            let fixture = try MicImageFixture(target: target)
            defer { fixture.remove() }
            let session = MicSessionDouble(faultPoint: point, faultError: error)
            let journal = MicJournalDouble()
            let pair = makeCoordinator(session: session, journal: journal)
            await #expect(throws: error) { try await pair.device.install(target: target, imageURL: fixture.image) }
            #expect(await session.endCount == 0)
            #expect(await session.releases == (point == "acquire" ? 0 : 1))
            let disconnected: Bool
            if case .disconnected = error { disconnected = true } else { disconnected = false }
            #expect(await session.aborts == (disconnected || ["acquire", "query"].contains(point) ? 0 : 1))
            #expect(await session.sizes.count == (["first": 1, "middle": 2, "last": 3][point] ?? 0))
            #expect(await journal.pending == nil)
            #expect(await pair.device.snapshot().phase == .failed)
            // A lost session cannot query/abort. Explicit device recovery must clear
            // the precommit receiving state before a fresh session can retry.
            if disconnected { await session.rebootIntoOldFirmware() }
            #expect(try await pair.device.install(target: target, imageURL: fixture.image).phase == .succeeded)
            #expect(await session.endCount == 1)
            #expect(await journal.pending == nil)
        }
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], ["end", "confirm", "unknownEnd"])
    func postcommitUncertaintyKeepsJournalAndReconcilesWithoutReplay(
        target: DeviceFirmwareTarget, point: String
    ) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let journal = MicJournalDouble()
        if point == "unknownEnd" {
            // Still running the old version after install: the outcome is unknown, reboot and reinstall are both blocked, and reconciliation converges after the App restarts.
            let session = MicSessionDouble(staysOld: true)
            let pair = makeCoordinator(session: session, journal: journal, timeout: .milliseconds(10))
            await #expect(throws: DeviceFirmwareUpdateError.installationUnverified) {
                try await pair.device.install(target: target, imageURL: fixture.image)
            }
            #expect(await pair.device.snapshot().phase == .outcomeUnknown)
            #expect(await journal.pending != nil)
            await #expect(throws: DeviceFirmwareUpdateError.unresolvedActivation) {
                try await pair.screen.restartCurrentDevice()
            }
            let replacement = MicSessionDouble(initialRevision: 0x01020304)
            let restarted = makeCoordinator(session: replacement, journal: journal)
            let result = try await restarted.device.reconcile(target: target)
            #expect(result.phase == .succeeded)
            #expect(await replacement.endCount == 0)
            #expect(await journal.pending == nil)
            return
        }
        let session = MicSessionDouble(faultPoint: point, faultError: .disconnected("USB removed"))
        let pair = makeCoordinator(session: session, journal: journal)
        await #expect(throws: MicFirmwareTransportError.self) { try await pair.device.install(target: target, imageURL: fixture.image) }
        #expect(await pair.device.snapshot().phase == .outcomeUnknown)
        #expect(await journal.pending != nil)
        #expect(await session.endCount == 1)
        #expect(await session.aborts == 0)
        #expect(await session.releases == 1)
        await #expect(throws: DeviceFirmwareUpdateError.unresolvedActivation) {
            try await pair.device.install(target: target, imageURL: fixture.image)
        }
        let reconnected = MicSessionDouble(initialRevision: 0x01020304)
        let restarted = makeCoordinator(session: reconnected, journal: journal)
        #expect(try await restarted.device.reconcile(target: target).phase == .succeeded)
        #expect(await reconnected.beginCount == 0)
        #expect(await reconnected.endCount == 0)
        #expect(await journal.pending == nil)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], ["wrongRevision", "offset"])
    func invalidRunningEvidenceNeverCompletesActivation(target: DeviceFirmwareTarget, defect: String) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble(confirmationDefect: defect)
        let journal = MicJournalDouble()
        let pair = makeCoordinator(session: session, journal: journal, timeout: .milliseconds(50))
        await #expect(throws: DeviceFirmwareUpdateError.installationUnverified) {
            try await pair.device.install(target: target, imageURL: fixture.image)
        }
        #expect(await pair.device.snapshot().phase == .outcomeUnknown)
        #expect(await session.endCount == 1)
        #expect(await session.aborts == 0)
        #expect(await session.releases == 1)
        #expect(await journal.pending != nil)
    }

    @Test(arguments: [UInt8(0), 1, 0x80])
    func abortRequiresObservedPrecommitState(recoveryState: UInt8) async throws {
        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        let session = MicSessionDouble(faultPoint: "middle", recoveryState: recoveryState)
        let pair = makeCoordinator(session: session, journal: MicJournalDouble())
        await #expect(throws: MicFirmwareTransportError.self) { try await pair.device.install(target: .tx, imageURL: fixture.image) }
        #expect(await session.aborts == ([1, 2, 3].contains(recoveryState) ? 1 : 0))
        #expect(await session.endCount == 0)
        #expect(await session.releases == 1)
    }

    @Test(arguments: ["query", "abort"])
    func failedRecoveryIsVisibleAndReleasesTheSession(point: String) async throws {
        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        let session = MicSessionDouble(faultPoint: "middle", recoveryFailure: point)
        let pair = makeCoordinator(session: session, journal: MicJournalDouble())
        await #expect(throws: MicFirmwareTransportError.self) { try await pair.device.install(target: .tx, imageURL: fixture.image) }
        #expect(await pair.device.snapshot().failure?.description.contains("Recovery query/abort failed") == true)
        #expect(await session.endCount == 0)
        #expect(await session.releases == 1)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], ["load"])
    func journalFailuresNeverAuthorizeAnotherEnd(target: DeviceFirmwareTarget, point: String) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble()
        let journal = MicJournalDouble(faultPoint: point)
        let pair = makeCoordinator(session: session, journal: journal)
        await #expect(throws: MicFirmwareJournalError.self) { try await pair.device.install(target: target, imageURL: fixture.image) }
        #expect(await session.endCount == (point == "resolve" ? 1 : 0))
        #expect(await session.releases == (point == "load" ? 0 : 1))
        #expect(await pair.device.snapshot().phase == .outcomeUnknown)
        await #expect(throws: (any Error).self) { try await pair.device.install(target: target, imageURL: fixture.image) }
        #expect(await session.endCount == (point == "resolve" ? 1 : 0))
        #expect(await session.beginCount == (point == "load" ? 0 : 1))
    }

    /// Whether to flash a version is decided only once by the workflow at inspect time; the inner install query only blocks "not idle",
    /// and does no version recheck — a device that reports no version (revision 0) is also allowed to be flashed.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], [UInt32(0x01020304), 0x01020305])
    func liveSessionRevisionDoesNotReGateInstall(target: DeviceFirmwareTarget, revision: UInt32) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble(preEndRevisions: [1, revision])
        let journal = MicJournalDouble()
        let imageURL = fixture.image
        let pair = makeCoordinator(session: session, journal: journal, bundledFirmware: { _ in (imageURL, nil, nil) })
        let workflow = DeviceFirmwareWorkflowCoordinator(device: pair.device, screen: pair.screen,
            controller: ReadyController(), display: WorkflowDisplayDouble(), availableTargets: { [target] })
        try await workflow.startBundledUpdate()
        let result = try await waitForWorkflow(workflow)
        #expect(result.phase == .succeeded)
        #expect(await session.beginCount == 1)
        #expect(await session.endCount == 1)
    }

    @Test
    func activeBatchRejectsSecondStartAndDoesNotCancelAnAdmittedTransfer() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let gate = MicTestGate()
        let session = MicSessionDouble(gate: gate)
        let imageURL = fixture.image
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(), bundledFirmware: { _ in (imageURL, nil, nil) })
        let workflow = DeviceFirmwareWorkflowCoordinator(device: pair.device, screen: pair.screen,
            controller: ReadyController(), display: WorkflowDisplayDouble(), availableTargets: { [.rx] })
        try await workflow.startBundledUpdate()
        await gate.waitUntilEntered()
        #expect(await workflow.snapshot().phase == .installing)
        await #expect(throws: DeviceFirmwareUpdateError.busy) { try await workflow.startBundledUpdate() }
        await #expect(throws: DeviceFirmwareUpdateError.busy) { try await pair.device.install(target: .rx) }
        await #expect(throws: ScreenFirmwareDeviceRestartError.operationAlreadyInProgress) { try await pair.screen.restartCurrentDevice() }
        await workflow.cancelWaiting()
        await gate.open()
        #expect(try await waitForWorkflow(workflow).phase == .succeeded)
        #expect(await session.beginCount == 1)
        #expect(await session.endCount == 1)
        #expect(await session.aborts == 0)
    }

    private func waitForWorkflow(_ workflow: DeviceFirmwareWorkflowCoordinator) async throws -> DeviceFirmwareWorkflowSnapshot {
        for _ in 0..<400 {
            let result = await workflow.snapshot()
            if !result.isWorking { return result }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DeviceFirmwareUpdateError.invalidRequest("Workflow did not terminate")
    }

    /// When the device is not idle (in the middle of a previous OTA), direct install is explicitly rejected and does not blindly stack writes.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func directInstallRejectsNonIdleReceiver(target: DeviceFirmwareTarget) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let session = MicSessionDouble(initialState: 3)
        let journal = MicJournalDouble()
        let pair = makeCoordinator(session: session, journal: journal, controller: ReadyController())
        await #expect(throws: DeviceFirmwareUpdateError.self) {
            _ = try await pair.device.install(target: target, imageURL: fixture.image)
        }
        #expect(await session.beginCount == 0)
        #expect(await session.endCount == 0)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func manifestBindsTargetBytesAndRevision(target: DeviceFirmwareTarget) throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let inspector = TXRXFirmwareImageInspector()
        let image = try inspector.inspect(target: target, imageURL: fixture.image, manifestURL: nil)
        #expect(image.metadata.revision == 0x01020304)
        #expect(image.contents == fixture.bytes)
        #expect(throws: MicFirmwareImageError.self) {
            try inspector.inspect(target: target == .tx ? .rx : .tx, imageURL: fixture.image, manifestURL: nil)
        }
        try Data(repeating: 0, count: fixture.bytes.count).write(to: fixture.image)
        #expect(throws: MicFirmwareImageError.self) {
            try inspector.inspect(target: target, imageURL: fixture.image, manifestURL: nil)
        }
    }

    @Test
    func conflictingSizeAndCRCAndMissingManifestFailPreflight() throws {
        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        for change in ([["size": 1], ["image_crc16": 0], ["revision": 0], ["revision": true]] as [[String: Any]]) {
            var manifest = fixture.manifest
            manifest.merge(change) { _, new in new }
            try JSONSerialization.data(withJSONObject: manifest).write(to: fixture.manifestURL)
            #expect(throws: MicFirmwareImageError.self) {
                try TXRXFirmwareImageInspector().inspect(target: .tx, imageURL: fixture.image, manifestURL: nil)
            }
        }
        try FileManager.default.removeItem(at: fixture.manifestURL)
        #expect(throws: MicFirmwareImageError.self) {
            try TXRXFirmwareImageInspector().inspect(target: .tx, imageURL: fixture.image, manifestURL: nil)
        }
    }

    /// The BEGIN body is CRC16, revision and an 8-byte product number; the data block is at most 192 bytes; END can only be sent once.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func wireUsesExistingFramesAndRequiresMatchingStatus(target: DeviceFirmwareTarget) async throws {
        let fixture = try MicImageFixture(target: target)
        defer { fixture.remove() }
        let image = try TXRXFirmwareImageInspector().inspect(target: target, imageURL: fixture.image, manifestURL: nil)
        let cdc = MicCDCFixture(target: target)
        let session = MicFirmwareMaintenanceSession(cdc: cdc.session, target: target, commandTimeout: .milliseconds(50))
        try await session.negotiate()
        #expect(try await session.query().isRunning)
        #expect(try await session.begin(image: image).state == 2)
        #expect(try await session.writeChunk(offset: 0, data: image.contents.prefix(192)).nextOffset == 192)
        _ = try await session.end()
        await #expect(throws: MicFirmwareTransportError.self) { try await session.end() }
        await session.release()
        let requests = cdc.requests
        let begin = try #require(requests.first { $0.operation == .controllerBegin || $0.operation == .receiverBegin })
        #expect(requests.map(\.operation) == [.capabilities, target.queryOperation, target.beginOperation,
            target.dataOperation, target.endOperation])
        #expect(begin.argument == UInt32(fixture.bytes.count))
        #expect(begin.payload.count == 14)
        #expect(Array(begin.payload.suffix(8)) == Array(image.metadata.productID.utf8) + [0])
        #expect(cdc.releases == 1)
    }

    @Test(arguments: ["missingStatus", "wrongSequence", "badOffset", "missingCapability", "disconnect", "reject"])
    func wireRejectsIncompleteOrUncorrelatedEvidence(mode: String) async throws {
        let cdc = MicCDCFixture(target: .rx, mode: mode)
        let session = MicFirmwareMaintenanceSession(cdc: cdc.session, target: .rx, commandTimeout: .milliseconds(20))
        if mode == "missingCapability" {
            await #expect(throws: MicFirmwareTransportError.unsupportedCapability) { try await session.negotiate() }
        } else {
            try await session.negotiate()
            await #expect(throws: MicFirmwareTransportError.self) { try await session.query() }
        }
        await session.release()
        #expect(await cdc.releases == 1)
    }

    @Test
    func journalSurvivesRestartAndRejectsCorruption() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let image = try TXRXFirmwareImageInspector().inspect(target: .rx, imageURL: fixture.image, manifestURL: nil)
        let url = fixture.directory.appendingPathComponent("activation.json")
        let record = MicFirmwareActivationRecord(operationID: UUID(), image: image.metadata)
        let journal = MicFirmwareActivationJournal(url: url)
        try await journal.reserve(record)
        let restarted = MicFirmwareActivationJournal(url: url)
        #expect(try await restarted.load() == record)
        await #expect(throws: MicFirmwareJournalError.pendingActivation) { try await restarted.reserve(record) }
        await #expect(throws: MicFirmwareJournalError.identityMismatch) { try await restarted.resolve(operationID: UUID()) }
        try await restarted.resolve(operationID: record.operationID)
        #expect(try await journal.load() == nil)
        try Data("garbage".utf8).write(to: url)
        await #expect(throws: MicFirmwareJournalError.self) { try await journal.load() }
    }

    /// A lost END receipt / a rejected END never resend; a reboot query rejected several times still has to converge to success through later observations.
    @Test
    func uncertainEndIsConfirmedWithoutReplay() async throws {
        for target in [DeviceFirmwareTarget.tx, .rx] {
            let fixture = try MicImageFixture(target: target)
            defer { fixture.remove() }
            let session = MicSessionDouble(endTimeout: true)
            let journal = MicJournalDouble()
            let pair = makeCoordinator(session: session, journal: journal)
            let result = try await pair.device.install(target: target, imageURL: fixture.image)
            #expect(result.phase == .succeeded)
            #expect(result.progress?.completedByteCount == fixture.bytes.count)
            #expect(await session.endCount == 1)
            #expect(await session.releases == 1)
            #expect(await session.sizes == [192, 192, 16])
            #expect(await journal.pending == nil)
        }

        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        let session = MicSessionDouble(endRejected: true, postEndQueryFailures: 2)
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(), timeout: .seconds(3))
        let result = try await pair.device.install(target: .tx, imageURL: fixture.image)
        #expect(result.phase == .succeeded)
        #expect(await session.endCount == 1)
        #expect(await session.queryCount >= 4)
        #expect(await session.aborts == 0)
    }

    @Test
    func journalWriteFailureSendsNoEndAndReleasesSession() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let session = MicSessionDouble()
        let journal = MicJournalDouble(failWrite: true)
        let pair = makeCoordinator(session: session, journal: journal)
        await #expect(throws: MicFirmwareJournalError.self) {
            try await pair.device.install(target: .rx, imageURL: fixture.image)
        }
        #expect(await session.endCount == 0)
        #expect(await session.releases == 1)
    }

    @Test
    func wrongOffsetNeverCommitsAndAbortsOnlyPrecommitState() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let session = MicSessionDouble(wrongOffset: true)
        let pair = makeCoordinator(session: session, journal: MicJournalDouble())
        await #expect(throws: MicFirmwareTransportError.self) {
            try await pair.device.install(target: .rx, imageURL: fixture.image)
        }
        #expect(await session.endCount == 0)
        #expect(await session.aborts == 1)
        #expect(await session.releases == 1)
    }

    @Test
    func oldP4EntryAndNewOperationsAreExcludedDuringMicInstall() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let gate = MicTestGate()
        let session = MicSessionDouble(gate: gate)
        let pair = makeCoordinator(session: session, journal: MicJournalDouble())
        let imageURL = fixture.image
        let installation = Task { try await pair.device.install(target: .rx, imageURL: imageURL) }
        await gate.waitUntilEntered()
        await #expect(throws: ScreenFirmwareDeviceRestartError.operationAlreadyInProgress) {
            try await pair.screen.restartCurrentDevice()
        }
        await #expect(throws: DeviceFirmwareUpdateError.busy) { try await pair.device.inspect(target: .tx) }
        #expect(try await pair.device.status(target: .rx).phase == .preparing)
        await gate.open()
        #expect(try await installation.value.phase == .succeeded)
    }

    @Test
    func productEntryUsesBundledFirmwareWithoutFileSelection() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let url = fixture.image
        let pair = makeCoordinator(session: MicSessionDouble(), journal: MicJournalDouble(), bundledFirmware: { target in
            #expect(target == .rx)
            return (url, nil, nil)
        })
        #expect(try await pair.device.preflight(target: .rx).version == "1.2.3.4")
        #expect(try await pair.device.install(target: .rx).phase == .succeeded)
    }

    /// Precondition gate that the controller is present for TX OTA IO (RX has no such gate, see rxReconciliation…).
    @Test
    func controllerTargetWaitsForControllerBeforeAnyOTAIO() async throws {
        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        let session = MicSessionDouble()
        let controller = WorkflowControllerDouble()
        let display = WorkflowDisplayDouble()
        let url = fixture.image
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(), controller: controller,
            screenInspector: WorkflowP4Inspector(), bundledFirmware: { _ in (url, nil, nil) })
        let workflow = DeviceFirmwareWorkflowCoordinator(device: pair.device, screen: pair.screen,
            controller: controller, display: display, availableTargets: { [.tx] },
            controllerSettleTimeout: .seconds(5), controllerPollInterval: .milliseconds(10))
        try await workflow.startBundledUpdate()
        for _ in 0..<200 {
            if await controller.checks > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await workflow.snapshot().phase == .waitingForController)
        #expect(await session.queryCount == 0)
        #expect(await session.endCount == 0)
        await #expect(throws: ScreenFirmwareDeviceRestartError.operationAlreadyInProgress) { try await pair.screen.restartCurrentDevice() }
        await workflow.cancelWaiting()
        for _ in 0..<200 {
            if await workflow.snapshot().phase == .idle { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await workflow.snapshot().phase == .idle)
        #expect(await session.endCount == 0)
    }

    @Test
    func connectingControllerContinuesWithoutASecondClickAndSkipsAbsentTargets() async throws {
        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        let url = fixture.image
        let session = MicSessionDouble()
        let controller = WorkflowControllerDouble()
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(), controller: controller,
            bundledFirmware: { target in #expect(target == .tx); return (url, nil, nil) })
        let workflow = DeviceFirmwareWorkflowCoordinator(device: pair.device, screen: pair.screen,
            controller: controller, display: WorkflowDisplayDouble(), availableTargets: { [.tx] },
            controllerSettleTimeout: .seconds(5), controllerPollInterval: .milliseconds(10))
        try await workflow.startBundledUpdate()
        for _ in 0..<200 {
            if await controller.checks > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await session.endCount == 0)
        await controller.connect()
        for _ in 0..<500 {
            if await workflow.snapshot().phase == .succeeded { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await workflow.snapshot().completedTargets == [.tx])
        #expect(await session.endCount == 1)
        await workflow.refresh()
        #expect(await workflow.snapshot().phase == .succeeded)
    }

    @Test
    func historicalUSBPresenceDoesNotPassControllerGate() async throws {
        let cdc = MicCDCFixture(target: .tx, mode: "controllerAbsent")
        let session = MicFirmwareMaintenanceSession(cdc: cdc.session, target: .tx)
        let observation = try await session.readControllerUSB()
        #expect(!observation.isReady)
        await session.release()
    }

    /// A revision of 0 in the status means the device is online but reports no version; it is not a protocol error.
    @Test
    func wireAcceptsZeroRevisionAsUnknownVersion() async throws {
        let cdc = MicCDCFixture(target: .rx, mode: "zeroRevision")
        let session = MicFirmwareMaintenanceSession(cdc: cdc.session, target: .rx, commandTimeout: .milliseconds(50))
        try await session.negotiate()
        let observation = try await session.query()
        #expect(observation.isRunning)
        #expect(observation.revision == 0)
        await session.release()
    }

    /// The controller-present gate belongs only to TX (the USB Host write channel); RX direct install does not check the controller.
    @Test
    func directTXInstallCannotBypassControllerCheck() async throws {
        let fixture = try MicImageFixture(target: .tx)
        defer { fixture.remove() }
        let session = MicSessionDouble()
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(), controller: WorkflowControllerDouble())
        await #expect(throws: ControllerUSBCheckError.notConnected) { try await pair.device.install(target: .tx, imageURL: fixture.image) }
        #expect(await session.endCount == 0)
        #expect(await session.queryCount == 0)
    }

    @Test
    func directRXInstallDoesNotRequireControllerUSB() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        let session = MicSessionDouble()
        let pair = makeCoordinator(session: session, journal: MicJournalDouble(), controller: WorkflowControllerDouble())
        let result = try await pair.device.install(target: .rx, imageURL: fixture.image)
        #expect(result.phase == .succeeded)
        #expect(await session.endCount == 1)
    }

    @Test
    func uiCommandPayloadStaysFourBytesInsideAMaintenanceRequest() throws {
        #expect(try DeviceOTAUICommand.payload(phase: 2, target: 2, ordinal: 1, total: 2) == Data([2, 1, 2, 0]))
        #expect(throws: DeviceOTAUICommand.CodecError.self) {
            try DeviceOTAUICommand.payload(phase: 2, target: 0, ordinal: 0, total: 2)
        }
        let request = try USBMaintenanceRequest(
            operation: .workflowDisplay, sequence: 7, argument: 2, payload: DeviceOTAUICommand.payload(phase: 3, target: 2, ordinal: 1, total: 1))
        // Operation, sequence number, parameter (phase), then a 4-byte body.
        #expect(request.encoded().map { String(format: "%02x", $0) }.joined() == "7007000200000002010100")
    }

    @Test
    func uiLifecycleRequiresTheWorkflowDisplayCapabilityAndFourBytePayload() async throws {
        let cdc = MicCDCFixture(target: .tx)
        let session = MicFirmwareMaintenanceSession(cdc: cdc.session, target: .tx)
        try await session.showWorkflow(.init(phase: .transferring, target: .rx, ordinal: 1, total: 1))
        let requests = cdc.requests
        #expect(requests.map(\.operation) == [.capabilities, .workflowDisplay])
        #expect(requests.last?.argument == 2)
        #expect(requests.last?.payload == Data([3, 1, 1, 0]))
        await session.release()

        let incapable = MicCDCFixture(target: .tx, mode: "noWorkflowDisplay")
        let session2 = MicFirmwareMaintenanceSession(cdc: incapable.session, target: .tx)
        await #expect(throws: DeviceFirmwareDisplayError.unsupported) {
            try await session2.showWorkflow(.init(phase: .transferring, target: .rx, ordinal: 1, total: 1))
        }
        await session2.release()
    }

    @Test
    func invalidManifestDoesNotAcquireTransport() async throws {
        let fixture = try MicImageFixture(target: .rx)
        defer { fixture.remove() }
        try FileManager.default.removeItem(at: fixture.manifestURL)
        let session = MicSessionDouble()
        let pair = makeCoordinator(session: session, journal: MicJournalDouble())
        await #expect(throws: MicFirmwareImageError.self) {
            try await pair.device.install(target: .rx, imageURL: fixture.image)
        }
        #expect(await session.queryCount == 0)
        #expect(await session.releases == 0)
    }
}

struct MicImageFixture {
    let directory: URL
    let image: URL
    let manifestURL: URL
    let bytes = Data((0..<400).map { UInt8($0 % 251) })
    let manifest: [String: Any]
    init(target: DeviceFirmwareTarget) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mic-test-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        image = directory.appendingPathComponent("update.bin")
        manifestURL = URL(fileURLWithPath: image.path + ".manifest.json")
        manifest = ["protocol": target == .tx ? "sv-tx-usb-ota-v1" : "sv-rx-uart-ota-v1",
            "product_id": target == .tx ? "AC710TX" : "AC710RX", "revision": 0x01020304,
            "image_size": bytes.count, "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
            "image_crc16": Int(TXRXFirmwareImageInspector.crc16(bytes))]
        try bytes.write(to: image)
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private extension DeviceFirmwareTarget {
    var queryOperation: USBMaintenanceOperation { self == .tx ? .controllerStatus : .receiverStatus }
    var beginOperation: USBMaintenanceOperation { self == .tx ? .controllerBegin : .receiverBegin }
    var endOperation: USBMaintenanceOperation { self == .tx ? .controllerEnd : .receiverEnd }
    var dataOperation: USBMaintenanceOperation { self == .tx ? .controllerData : .receiverData }
}

/// Answers per the firmware bridge semantics: first reply with a `0x84` status, then the ACK; the ACK's parameter is the offset in the status.
private final class MicCDCFixture: @unchecked Sendable {
    let session = MaintenanceSessionDouble()
    private let target: DeviceFirmwareTarget
    private let mode: String
    private let lock = NSLock()
    private var offset: UInt32 = 0

    init(target: DeviceFirmwareTarget, mode: String = "good") {
        self.target = target; self.mode = mode
        session.debugResponder = { command in
            if command == "SVDBG:TXUSB SHIP_STATUS" {
                return [.line("SVDBG:TXUSB usage=TXUSB STATUS|QUERY")]
            }
            return [.line("SVDBG:TXUSB state=READY usb_now=\(mode == "controllerAbsent" ? 0 : 1) usb_seen=1 enum=1 protocol=1")]
        }
        session.responder = { [self] request, _ in respond(to: request) }
    }

    var requests: [USBMaintenanceRequest] { session.requests }
    var releases: Int { session.releaseCount }

    private func respond(to request: USBMaintenanceRequest) -> [FirmwareMaintenanceSessionEvent] {
        switch request.operation {
        case .capabilities:
            var flags: UInt16 = 0x77
            if mode == "noWorkflowDisplay" { flags &= ~0x10 }
            if mode == "missingCapability" { flags &= ~(target == .tx ? 0x02 : 0x04) }
            return [.result(.capabilities(for: request, flags: flags))]
        case .workflowDisplay:
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        default:
            break
        }
        if mode == "disconnect" { return [.disconnected(reason: "unplugged")] }
        if mode == "reject" { return [.result(.rejection(for: request, "device busy"))] }
        var state: UInt8 = 0
        let current: UInt32
        switch request.operation {
        case .controllerBegin, .receiverBegin:
            state = 2
            lock.withLock { offset = 0 }
            current = 0
        case .controllerData, .receiverData:
            state = 3
            current = request.argument + UInt32(request.payload.count)
            lock.withLock { offset = current }
        case .controllerStatus, .receiverStatus:
            current = lock.withLock { offset }
        default:
            current = 0
        }
        var events: [FirmwareMaintenanceSessionEvent] = []
        if mode != "missingStatus" {
            // A status that does not match the request number cannot end this one.
            let sequence = mode == "wrongSequence" ? request.sequence &+ 1 : request.sequence
            events.append(.result(USBMaintenanceResult(operation: request.operation, sequence: sequence, detail: .bridge(
                .init(state: state, detail: 0, nextOffset: current, maximumChunkLength: 192,
                      revision: mode == "zeroRevision" ? 0 : 0x0100_0001)))))
        }
        events.append(.result(USBMaintenanceResult(operation: .receiverStatus, sequence: 65000,
            detail: .acknowledgement(argument: 0, acceptedLength: 0))))
        events.append(.result(.acknowledgement(for: request, argument: mode == "badOffset" ? 999 : current)))
        return events
    }
}

actor MicSessionDouble: MicFirmwareSession, MicFirmwareSessionStarter {
    private let faultPoint: String?
    private let faultError: MicFirmwareTransportError
    private let recoveryState: UInt8?
    private let recoveryFailure: String?
    private let confirmationDefect: String?
    private let responseDefect: String?
    private let postEndFailureAt: Int?
    private var faultInjected = false
    private var transportDisconnected = false
    let endTimeout: Bool
    let endRejected: Bool
    var postEndQueryFailures: Int
    let staysOld: Bool
    let wrongOffset: Bool
    var revision: UInt32
    var offset = 0
    var state: UInt8 = 0
    var endCount = 0
    var releases = 0
    var queryCount = 0
    var firstPostGapGoodAt: ContinuousClock.Instant?
    var aborts = 0
    private var preEndRevisions: [UInt32]
    var beginCount = 0
    var sizes: [Int] = []
    let gate: MicTestGate?
    var postEndRevisions: [UInt32]
    init(endTimeout: Bool = false, endRejected: Bool = false, postEndQueryFailures: Int = 0, staysOld: Bool = false, wrongOffset: Bool = false, initialRevision: UInt32 = 1, initialState: UInt8 = 0, gate: MicTestGate? = nil, postEndRevisions: [UInt32] = [], preEndRevisions: [UInt32] = [], faultPoint: String? = nil,
         faultError: MicFirmwareTransportError = .timeout, recoveryState: UInt8? = nil,
         recoveryFailure: String? = nil, confirmationDefect: String? = nil,
         responseDefect: String? = nil, postEndFailureAt: Int? = nil) {
        self.responseDefect = responseDefect; self.postEndFailureAt = postEndFailureAt
        self.faultPoint = faultPoint; self.faultError = faultError; self.recoveryState = recoveryState
        self.recoveryFailure = recoveryFailure; self.confirmationDefect = confirmationDefect
        self.preEndRevisions = preEndRevisions
        self.endRejected = endRejected; self.postEndQueryFailures = postEndQueryFailures
        self.gate = gate; self.postEndRevisions = postEndRevisions
        self.endTimeout = endTimeout; self.staysOld = staysOld; self.wrongOffset = wrongOffset; revision = initialRevision
        state = initialState
    }
    private func inject(_ point: String) throws {
        if faultPoint == point && !faultInjected {
            faultInjected = true
            if case .disconnected = faultError { transportDisconnected = true }
            throw faultError
        }
    }
    func rebootIntoOldFirmware() { state = 0; offset = 0; revision = 1 }
    func acquire(target: DeviceFirmwareTarget) throws -> any MicFirmwareSession {
        transportDisconnected = false
        try inject("acquire")
        return self
    }
    func observation() -> MicFirmwareObservation {
        .init(state: state, detail: 0, nextOffset: offset, maximumChunkSize: 192, revision: revision)
    }
    private func response(for stage: String) -> MicFirmwareObservation {
        guard let defect = responseDefect, defect.hasPrefix(stage + "-") else { return observation() }
        return .init(state: defect.hasSuffix("state") ? 0 : state,
            detail: defect.hasSuffix("detail") ? 1 : 0,
            nextOffset: offset + (defect.hasSuffix("offset") ? 1 : 0),
            maximumChunkSize: defect.hasSuffix("chunk") ? 128 : 192, revision: revision)
    }
    func query() throws -> MicFirmwareObservation {
        queryCount += 1
        if transportDisconnected { throw MicFirmwareTransportError.disconnected("session lost") }
        if endCount > 0 {
            if queryCount == postEndFailureAt { throw faultError }
            if let postEndFailureAt, queryCount == postEndFailureAt + 1 { firstPostGapGoodAt = .now }
            try inject("confirm")
            if let confirmationDefect {
                return .init(state: confirmationDefect == "busy" ? 3 : 0,
                    detail: confirmationDefect == "error" ? 1 : 0,
                    nextOffset: confirmationDefect == "offset" ? 400 : 0, maximumChunkSize: 192,
                    revision: confirmationDefect == "wrongRevision" ? 1 : 0x01020304)
            }
        }
        if queryCount == 1 { try inject("query") }
        if faultInjected && endCount == 0 {
            if recoveryFailure == "query" { throw MicFirmwareTransportError.disconnected("recovery query") }
            if let recoveryState { state = recoveryState }
        }
        if endCount == 0 && !preEndRevisions.isEmpty { revision = preEndRevisions.removeFirst() }
        if endCount > 0 && postEndQueryFailures > 0 {
            postEndQueryFailures -= 1
            throw MicFirmwareTransportError.deviceRejected("reboot not ready")
        }
        if endCount > 0 && !postEndRevisions.isEmpty { revision = postEndRevisions.removeFirst() }
        return observation()
    }
    func begin(image: MicFirmwareArtifact) async throws -> MicFirmwareObservation {
        beginCount += 1
        await gate?.enter()
        state = 2; try inject("begin"); return response(for: "begin")
    }
    func writeChunk(offset: Int, data: Data) throws -> MicFirmwareObservation {
        sizes.append(data.count); self.offset = offset + data.count + (wrongOffset ? 1 : 0); state = 3
        try inject(offset == 0 ? "first" : (offset == 192 ? "middle" : "last"))
        return response(for: "data")
    }
    func end() throws -> MicFirmwareObservation {
        endCount += 1; state = 0; offset = 0
        if !staysOld { revision = 0x01020304 }
        try inject("end")
        if endTimeout { throw MicFirmwareTransportError.timeout }
        if endRejected { throw MicFirmwareTransportError.deviceRejected("END reply uncertain") }
        return observation()
    }
    func abort() throws -> MicFirmwareObservation {
        aborts += 1
        if recoveryFailure == "abort" { throw MicFirmwareTransportError.disconnected("recovery abort") }
        state = 0; offset = 0; return observation()
    }
    func release() { releases += 1 }
}

actor MicJournalDouble: MicFirmwareActivationJournalStore {
    var pending: MicFirmwareActivationRecord?
    var archived: [MicFirmwareActivationRecord] = []
    func archiveFailedUpdate() async throws {
        if let pending { archived.append(pending) }
        pending = nil
    }
    let failWrite: Bool
    let faultPoint: String?
    init(failWrite: Bool = false, faultPoint: String? = nil) { self.failWrite = failWrite; self.faultPoint = faultPoint }
    func load() throws -> MicFirmwareActivationRecord? {
        if faultPoint == "load" { throw MicFirmwareJournalError.unreadable("test") }
        return pending
    }
    func reserve(_ record: MicFirmwareActivationRecord) throws {
        if failWrite { throw MicFirmwareJournalError.writeFailed("test") }
        guard pending == nil else { throw MicFirmwareJournalError.pendingActivation }
        pending = record
        if faultPoint == "reserveAfterWrite" { throw MicFirmwareJournalError.writeFailed("sync failed after write") }
    }
    func resolve(operationID: UUID) throws {
        if faultPoint == "resolve" { throw MicFirmwareJournalError.writeFailed("resolve sync") }
        guard pending?.operationID == operationID else { throw MicFirmwareJournalError.identityMismatch }
        pending = nil
    }
}

struct UnusedScreenTransfer: ScreenFirmwareTransferPort {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer {
        throw DeviceFirmwareUpdateError.invalidRequest("unused")
    }
    func sendActivationEnd() async throws {}
    func release() async {}
}
struct UnusedScreenInspector: ScreenFirmwareDeviceInspector {
    func queryRunningFirmwareVersion() async throws -> String { throw DeviceFirmwareUpdateError.invalidRequest("unused") }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation { throw DeviceFirmwareUpdateError.invalidRequest("unused") }
}
private struct EmptyScreenJournal: ScreenFirmwareActivationJournalStore {
    func archiveFailedUpdate() async throws {}
    func load() async throws -> ScreenFirmwareActivationRecord? { nil }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { .reserved }
    func resolve(operationID: UUID) async throws -> Bool { true }
}
private func makeCoordinator(session: MicSessionDouble, journal: MicJournalDouble, timeout: Duration = .seconds(2), stableDuration: Duration = .zero,
    pollInterval: Duration = .milliseconds(10),
    controller: any ControllerUSBSource = ReadyController(),
    screenInspector: any ScreenFirmwareImageInspector = ESP32P4FirmwareImageInspector(policy: .init(maximumImageSize: 5 * 1024 * 1024, allowedProjectNames: ["lvgl_demo_v9"])),
    bundledFirmware: @escaping DeviceFirmwareUpdateCoordinator.BundledFirmwareSource = { _ in
        throw DeviceFirmwareUpdateError.invalidRequest("no test bundle")
    })
    -> (device: DeviceFirmwareUpdateCoordinator, screen: ScreenFirmwareUpdateCoordinator) {
    let screen = ScreenFirmwareUpdateCoordinator(transfer: UnusedScreenTransfer(), deviceInspector: UnusedScreenInspector(),
        activationJournal: EmptyScreenJournal(), validatePeripheralActivation: {
            guard try await journal.load() == nil else { throw DeviceFirmwareUpdateError.unresolvedActivation }
        })
    let device = DeviceFirmwareUpdateCoordinator(screen: screen, controller: controller, screenInspector: screenInspector,
        assetsInspector: ScreenUIAssetImageInspector(), micInspector: TXRXFirmwareImageInspector(), provider: session,
        journal: journal, bundledFirmware: bundledFirmware, stableDuration: stableDuration,
        confirmationTimeout: { _ in timeout }, confirmationPollInterval: pollInterval)
    return (device, screen)
}

actor MicTestGate {
    private var entered = false
    private var arrival: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    func enter() async {
        entered = true
        arrival?.resume(); arrival = nil
        await withCheckedContinuation { release = $0 }
    }
    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { arrival = $0 }
    }
    func open() { release?.resume(); release = nil }
}

struct ReadyController: ControllerUSBSource {
    func checkControllerUSB() async throws -> ControllerUSBObservation { .init(connected: true, protocolReady: true) }
}

actor WorkflowControllerDouble: ControllerUSBSource {
    private var ready = false
    var checks = 0
    func connect() { ready = true }
    func checkControllerUSB() -> ControllerUSBObservation {
        checks += 1
        return .init(connected: ready, protocolReady: ready)
    }
}
actor WorkflowDisplayDouble: DeviceFirmwareWorkflowPresentationPort {
    var phases: [DeviceFirmwareDisplayPhase] = []
    func presentFirmwareWorkflow(_ state: DeviceFirmwareDisplayState) { phases.append(state.phase) }
}
private struct WorkflowP4Inspector: ScreenFirmwareImageInspector {
    func inspectImage(at url: URL) throws -> ScreenFirmwareImageArtifact {
        .init(metadata: .init(url: url, displayName: "p4.bin", projectName: "lvgl_demo_v9", version: "1.0.0",
            buildDate: "test", byteCount: 1, sha256: String(repeating: "a", count: 64), elfSHA256: String(repeating: "b", count: 64)), contents: Data([1]))
    }
}
