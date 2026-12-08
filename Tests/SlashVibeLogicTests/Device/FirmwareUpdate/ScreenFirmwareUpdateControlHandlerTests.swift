import CryptoKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct ScreenFirmwareUpdateControlHandlerTests {
    @Test
    func preflightInspectsExactlyOnceWithoutStartingTransfer() async {
        let fixture = ControlHandlerFixture()
        let request = ScreenFirmwareUpdateControlRequest(
            id: UUID(),
            command: .preflight,
            path: fixture.artifact.metadata.url.path
        )

        let response = await fixture.handler.handle(request)

        #expect(response.ok)
        #expect(response.image == fixture.artifact.metadata)
        #expect(response.snapshot == .idle)
        #expect(fixture.imageInspector.inspectionCount == 1)
        #expect(await fixture.transfer.prepareCount() == 0)
        #expect(await fixture.transfer.endCount() == 0)
    }

    @Test
    func pendingActivationBlocksPreflightBeforeInspection() async {
        let fixture = ControlHandlerFixture(pendingRecord: controlActivationRecord())

        let response = await fixture.handler.handle(.init(
            id: UUID(),
            command: .preflight,
            path: fixture.artifact.metadata.url.path
        ))

        #expect(response.ok == false)
        #expect(response.error?.code == "invalid_request")
        #expect(response.snapshot?.phase == .outcomeUnknown)
        #expect(fixture.imageInspector.inspectionCount == 0)
        #expect(await fixture.transfer.prepareCount() == 0)
    }

    @Test
    func preflightRechecksCoordinatorAfterSlowInspection() async throws {
        let imageInspector = ControlImageInspectorDouble(
            artifact: controlArtifact(),
            blocksInspection: true
        )
        let fixture = ControlHandlerFixture(deviceObservation: controlDeviceObservation(version: "0.1.78"), imageInspector: imageInspector)
        let preflight = Task {
            await fixture.handler.handle(.init(
                id: UUID(),
                command: .preflight,
                path: fixture.artifact.metadata.url.path
            ))
        }
        await imageInspector.waitUntilInspectionStarts()

        _ = try await fixture.coordinator.install(image: fixture.artifact)
        imageInspector.resumeInspection()
        let response = await preflight.value

        #expect(response.ok == false)
        #expect(response.error?.code == "invalid_request")
        #expect(response.snapshot?.phase == .awaitingReconciliation)
        #expect(response.image == nil)
    }

    @Test
    func installDelegatesToTheSingleCoordinator() async {
        let fixture = ControlHandlerFixture(deviceObservation: controlDeviceObservation(), beforeInstallObservation: controlDeviceObservation(version: "0.1.78"))

        let response = await fixture.handler.handle(.init(
            id: UUID(),
            command: .install,
            path: fixture.artifact.metadata.url.path
        ))

        #expect(response.ok)
        #expect(response.image == fixture.artifact.metadata)
        #expect(response.activation?.imageSHA256 == fixture.artifact.metadata.sha256)
        #expect(response.confirmation?.observation == controlDeviceObservation())
        #expect(response.snapshot?.phase == .idle)
        #expect(fixture.imageInspector.inspectionCount == 1)
        #expect(await fixture.transfer.prepareCount() == 1)
        #expect(await fixture.transfer.endCount() == 1)
        #expect(await fixture.transfer.releaseCount() == 1)
    }
    @Test
    func unsupportedVersionAndInvalidPathShapesFailClosed() async {
        let fixture = ControlHandlerFixture()
        let requests = [
            ScreenFirmwareUpdateControlRequest(version: 2, id: UUID(), command: .status),
            ScreenFirmwareUpdateControlRequest(id: UUID(), command: .status, path: "/tmp/a.bin"),
            ScreenFirmwareUpdateControlRequest(id: UUID(), command: .restart, path: "/tmp/a.bin"),
            ScreenFirmwareUpdateControlRequest(id: UUID(), command: .preflight),
            ScreenFirmwareUpdateControlRequest(id: UUID(), command: .install, path: "relative.bin"),
            ScreenFirmwareUpdateControlRequest(id: UUID(), command: .reconcile, path: "/tmp/a.bin"),
        ]

        for request in requests {
            let response = await fixture.handler.handle(request)
            #expect(response.ok == false)
            #expect(response.error?.code == "invalid_request")
        }
        #expect(fixture.imageInspector.inspectionCount == 0)
        #expect(await fixture.transfer.prepareCount() == 0)
        #expect(await fixture.deviceInspector.inspectionCount() == 0)

        // When the device cannot be read, echo a typed failure code instead of passing as success.
        let unreadable = await fixture.handler.handle(.init(id: UUID(), command: .inspect))
        #expect(unreadable.ok == false)
        #expect(unreadable.error?.code == "inspection_failed")
        #expect(unreadable.inspection == nil)
    }
}

struct ControlHandlerFixture: Sendable {
    let artifact: ScreenFirmwareImageArtifact
    let journal: ControlJournalDouble
    let transfer: ControlTransferDouble
    let deviceInspector: ControlDeviceInspectorDouble
    let deviceRestarter: ControlDeviceRestarterDouble
    let imageInspector: ControlImageInspectorDouble
    let coordinator: ScreenFirmwareUpdateCoordinator
    let handler: ScreenFirmwareUpdateControlHandler

    init(
        pendingRecord: ScreenFirmwareActivationRecord? = nil,
        deviceObservation: ScreenFirmwareDeviceObservation? = nil,
        imageInspector: ControlImageInspectorDouble? = nil,
        beforeInstallObservation: ScreenFirmwareDeviceObservation? = nil
    ) {
        let artifact = controlArtifact()
        let journal = ControlJournalDouble(record: pendingRecord)
        let transfer = ControlTransferDouble()
        let deviceInspector = ControlDeviceInspectorDouble(observation: deviceObservation, firstObservation: beforeInstallObservation)
        let deviceRestarter = ControlDeviceRestarterDouble()
        let imageInspector = imageInspector ?? ControlImageInspectorDouble(artifact: artifact)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: deviceInspector,
            activationJournal: journal,
            currentScreenEndpoint: { controlReadyScreenEndpoint() },
            restartDevice: { await deviceRestarter.restartCurrentDevice() },
            activationReconciliationAttempts: 1,
            sleep: { _ in }
        )
        self.artifact = artifact
        self.journal = journal
        self.transfer = transfer
        self.deviceInspector = deviceInspector
        self.deviceRestarter = deviceRestarter
        self.imageInspector = imageInspector
        self.coordinator = coordinator
        handler = ScreenFirmwareUpdateControlHandler(
            coordinator: coordinator,
            imageInspector: imageInspector
        )
    }
}

final class ControlImageInspectorDouble: ScreenFirmwareImageInspector, @unchecked Sendable {
    private let lock = NSLock()
    private let artifact: ScreenFirmwareImageArtifact
    private let blocksInspection: Bool
    private let inspectionGate = DispatchSemaphore(value: 0)
    private var count = 0
    private var inspectionStarted = false

    init(artifact: ScreenFirmwareImageArtifact, blocksInspection: Bool = false) {
        self.artifact = artifact
        self.blocksInspection = blocksInspection
    }

    var inspectionCount: Int { lock.withLock { count } }

    func inspectImage(at url: URL, manifestURL: URL?) throws -> ScreenFirmwareImageArtifact {
        lock.withLock {
            count += 1
            inspectionStarted = true
        }
        if blocksInspection { inspectionGate.wait() }
        return artifact
    }

    func waitUntilInspectionStarts() async {
        while !lock.withLock({ inspectionStarted }) { await Task.yield() }
    }

    func resumeInspection() {
        inspectionGate.signal()
    }
}

actor ControlJournalDouble: ScreenFirmwareActivationJournalStore {
    private var record: ScreenFirmwareActivationRecord?
    private var recordedLoadCount = 0

    init(record: ScreenFirmwareActivationRecord? = nil) {
        self.record = record
    }

    func load() -> ScreenFirmwareActivationRecord? {
        recordedLoadCount += 1
        return record
    }

    func reserve(
        _ record: ScreenFirmwareActivationRecord
    ) -> ScreenFirmwareActivationReservation {
        if let existing = self.record { return .existing(existing) }
        self.record = record
        return .reserved
    }

    func resolve(operationID: UUID) -> Bool {
        guard record?.operationID == operationID else { return false }
        record = nil
        return true
    }

    func loadCount() -> Int { recordedLoadCount }
    func current() -> ScreenFirmwareActivationRecord? { record }
}

actor ControlTransferDouble: ScreenFirmwareTransferPort {
    private var recordedPrepareCount = 0
    private var recordedEndCount = 0
    private var recordedReleaseCount = 0

    func prepare(
        image: ScreenFirmwareImageArtifact,
        progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void
    ) async -> ScreenFirmwarePreparedTransfer {
        recordedPrepareCount += 1
        let complete = ScreenFirmwareTransferProgress(
            completedByteCount: image.contents.count,
            totalByteCount: image.contents.count
        )
        await progress(complete)
        return .init(targetPartition: "ota_1", progress: complete)
    }

    func sendActivationEnd() {
        recordedEndCount += 1
    }

    func release() {
        recordedReleaseCount += 1
    }

    func prepareCount() -> Int { recordedPrepareCount }
    func endCount() -> Int { recordedEndCount }
    func releaseCount() -> Int { recordedReleaseCount }
}

actor ControlDeviceInspectorDouble: ScreenFirmwareDeviceInspector {
    private let observation: ScreenFirmwareDeviceObservation?
    private var count = 0

    private var firstObservation: ScreenFirmwareDeviceObservation?
    init(observation: ScreenFirmwareDeviceObservation?, firstObservation: ScreenFirmwareDeviceObservation?) {
        self.observation = observation
        self.firstObservation = firstObservation
    }

    func queryRunningFirmwareVersion() throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() throws -> ScreenFirmwareDeviceObservation {
        count += 1
        if let firstObservation { self.firstObservation = nil; return firstObservation }
        guard let observation else {
            throw ScreenFirmwareDeviceInspectionError.deviceNotReady
        }
        return observation
    }

    func inspectionCount() -> Int { count }
}

actor ControlDeviceRestarterDouble: ScreenFirmwareDeviceRestartPort {
    private var count = 0

    func restartCurrentDevice() {
        count += 1
    }

    func restartCount() -> Int { count }
}

private func controlArtifact() -> ScreenFirmwareImageArtifact {
    let contents = Data((0..<32).map(UInt8.init))
    return ScreenFirmwareImageArtifact(
        metadata: .init(
            url: URL(fileURLWithPath: "/tmp/lvgl_demo_v9.bin"),
            displayName: "lvgl_demo_v9.bin",
            projectName: "lvgl_demo_v9",
            version: "0.1.79",
            buildDate: "Aug 13 2026 16:32:02",
            byteCount: contents.count,
            sha256: SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined(),
            layoutSHA256: ScreenFirmwareLayout.sha256
        ),
        contents: contents
    )
}

private func controlActivationRecord() -> ScreenFirmwareActivationRecord {
    ScreenFirmwareActivationRecord(
        operationID: UUID(uuidString: "0B0CC4A2-2FC4-42A8-8793-491D2058503B")!,
        imageSHA256: String(repeating: "ab", count: 32),
        imageProjectName: "lvgl_demo_v9",
        imageVersion: "0.1.79",
        imageByteCount: 32,
        targetPartition: "ota_1",
        createdAt: Date(timeIntervalSince1970: 100)
    )
}

private func controlDeviceObservation(version: String = "0.1.79") -> ScreenFirmwareDeviceObservation {
    ScreenFirmwareDeviceObservation(
        bindingGeneration: .init(rawValue: 4),
        applicationName: "lvgl_demo_v9",
        version: version,
        runningPartition: "ota_1",
        configuredPartition: "ota_1",
        health: .init(state: "valid", pendingVerify: false)
    )
}

private func controlReadyScreenEndpoint() -> DeviceEndpointSnapshot {
    DeviceEndpointSnapshot(
        descriptor: .init(
            logicalEndpointID: .init(rawValue: "primary-screen"),
            role: .screen
        ),
        bindingGeneration: .init(rawValue: 4),
        status: .ready
    )
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
