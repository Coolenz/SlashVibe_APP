import CryptoKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeApp
@testable import SlashVibeDeviceClient

@Suite
struct ScreenFirmwareUpdateCompositionTests {
    /// TX's pre-firmware-write controller presence check (USB Host channel); RX goes over UART, and its first command is the firmware command.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func productionPeripheralInstallControllerGateIsTXOnly(target: DeviceFirmwareTarget) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = OfflineFirmwareSessionStarter()
        let composition = ScreenFirmwareUpdateComposition.make(provider: provider,
            deviceInspector: OfflineFirmwareDeviceInspector(), deviceRestarter: OfflineFirmwareDeviceRestarter(),
            currentScreenEndpoint: { nil }, isVoiceBusy: { false },
            journalURL: directory.appendingPathComponent("screen-activation.json"))
        // The package is passed in, the same way the install workflow hands each target its package.
        let fixture = try MicImageFixture(target: target, directory: directory)
        let package = StagedDeviceFirmwareFiles(imageURL: fixture.image, manifestURL: fixture.manifestURL,
            assetsURL: nil, totalBytes: Int64(fixture.bytes.count))

        if target == .tx {
            await #expect(throws: ControllerUSBCheckError.self) {
                try await composition.deviceCoordinator.install(target: target, files: package)
            }
            #expect(provider.acquireCount == 1)
            #expect(provider.debugCommands == ["SVDBG:TXUSB STATUS"])
        } else {
            await #expect(throws: MicFirmwareTransportError.self) {
                try await composition.deviceCoordinator.install(target: target, files: package)
            }
            #expect(provider.acquireCount == 1)
            #expect(provider.debugCommands.isEmpty)
            // RX's first command is the firmware command: read maintenance capabilities.
            #expect(provider.requests.map(\.operation) == [.capabilities])
        }
    }

    @Test(arguments: ["screen", "target-p4", "legacy-helper", "restart"], [false, true])
    func p4EntriesDoNotRequireTXButStillHonorPendingPeripheralActivation(entry: String, pendingActivation: Bool) async throws {
        let imageURL = try writeCurrentP4DescriptorFixture()
        let directory = imageURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = OfflineFirmwareSessionStarter()
        // Stop at the first P4 inspection, before any transfer. A TX gate would instead
        // acquire this deliberately offline CDC provider and never reach the inspector.
        let inspector = OfflineFirmwareDeviceInspector(error: .responseTimeout)
        let journalURL = directory.appendingPathComponent("screen-activation.json")
        let micJournal = MicFirmwareActivationJournal(url: directory.appendingPathComponent("mic-activation.json"))
        let pending = MicFirmwareActivationRecord(operationID: UUID(), image: .init(
            target: .tx, productID: "AC710TX", version: "1.1.0.111", revision: 0x0101006F,
            byteCount: 1, sha256: String(repeating: "a", count: 64)))
        if pendingActivation { try await micJournal.reserve(pending) }
        let composition = ScreenFirmwareUpdateComposition.make(provider: provider, deviceInspector: inspector,
            deviceRestarter: OfflineFirmwareDeviceRestarter(), currentScreenEndpoint: { nil }, isVoiceBusy: { false },
            journalURL: journalURL)

        if entry == "restart" {
            if pendingActivation {
                await #expect(throws: DeviceFirmwareUpdateError.unresolvedActivation) {
                    try await composition.coordinator.restartCurrentDevice()
                }
            } else { try await composition.coordinator.restartCurrentDevice() }
        } else if entry == "screen" {
            let artifact = try composition.imageInspector.inspectImage(at: imageURL)
            await #expect(throws: (any Error).self) { try await composition.coordinator.installAndActivate(image: artifact) }
        } else {
            let handler = ScreenFirmwareUpdateControlHandler(coordinator: composition.coordinator,
                deviceCoordinator: composition.deviceCoordinator, imageInspector: composition.imageInspector)
            let response = await handler.handle(.init(id: UUID(), command: .install, path: imageURL.path,
                target: entry == "target-p4" ? .p4 : nil))
            #expect(!response.ok)
            #expect(response.error?.code != "controller_usb_unavailable")
        }

        #expect(provider.acquireCount == 0)
        #expect(inspector.inspectionCount == (!pendingActivation && entry != "restart" ? 1 : 0))
        #expect(try await micJournal.load() == (pendingActivation ? pending : nil))
    }

    @Test
    func constructionIsOfflineAndUsesStableActivationJournalPath() async {
        let provider = OfflineFirmwareSessionStarter()
        let applicationSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let journalURL = ScreenFirmwareUpdateComposition.activationJournalURL(
            applicationSupportDirectory: applicationSupport
        )
        let deviceInspector = OfflineFirmwareDeviceInspector()

        let composition = ScreenFirmwareUpdateComposition.make(
            provider: provider,
            deviceInspector: deviceInspector,
            deviceRestarter: OfflineFirmwareDeviceRestarter(),
            currentScreenEndpoint: { nil }, isVoiceBusy: { false },
            journalURL: journalURL
        )

        #expect(await composition.coordinator.snapshot() == .idle)
        #expect(provider.acquireCount == 0)
        #expect(deviceInspector.inspectionCount == 0)
        #expect(FileManager.default.fileExists(atPath: journalURL.path) == false)
        #expect(journalURL == applicationSupport
            .appendingPathComponent("SlashVibe", isDirectory: true)
            .appendingPathComponent("FirmwareUpdate", isDirectory: true)
            .appendingPathComponent("screen-activation.json", isDirectory: false))
    }

    /// The app ships no device firmware of its own, so the engineering entry points have no built-in package to fall back to:
    /// a per-target preflight or install names its image, and a missing image is refused before anything reaches the device.
    @Test(arguments: [ScreenFirmwareUpdateControlCommand.preflight, .install])
    func engineeringDeviceEntriesRequireAnImagePath(command: ScreenFirmwareUpdateControlCommand) async throws {
        let provider = OfflineFirmwareSessionStarter()
        let composition = ScreenFirmwareUpdateComposition.make(
            provider: provider, deviceInspector: OfflineFirmwareDeviceInspector(),
            deviceRestarter: OfflineFirmwareDeviceRestarter(), currentScreenEndpoint: { nil }, isVoiceBusy: { false })
        let handler = ScreenFirmwareUpdateControlHandler(coordinator: composition.coordinator,
            deviceCoordinator: composition.deviceCoordinator, imageInspector: composition.imageInspector)
        for target in [DeviceFirmwareTarget.p4, .tx, .rx] {
            let response = await handler.handle(.init(id: UUID(), command: command, target: target))
            #expect(!response.ok)
            #expect(response.error?.code == "invalid_request")
            #expect(response.error?.message == ScreenFirmwareUpdateControlHandlerError.pathRequired(command).errorDescription)
        }
        #expect(provider.acquireCount == 0)
    }

    @Test
    func productionInspectorAcceptsCurrentP4ESPDescriptor() throws {
        let applicationSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let composition = ScreenFirmwareUpdateComposition.make(
            provider: OfflineFirmwareSessionStarter(),
            deviceInspector: OfflineFirmwareDeviceInspector(),
            deviceRestarter: OfflineFirmwareDeviceRestarter(),
            currentScreenEndpoint: { nil }, isVoiceBusy: { false },
            journalURL: ScreenFirmwareUpdateComposition.activationJournalURL(
                applicationSupportDirectory: applicationSupport
            )
        )
        let imageURL = try writeCurrentP4DescriptorFixture()
        defer { try? FileManager.default.removeItem(at: imageURL.deletingLastPathComponent()) }

        let artifact = try composition.imageInspector.inspectImage(at: imageURL)

        #expect(artifact.metadata.projectName == "lvgl_demo_v9")
        #expect(artifact.metadata.version == "0.1.79")
        #expect(artifact.metadata.buildDate == "Aug 13 2026 16:32:02")
    }

    @Test
    @MainActor
    func shutdownStopsDisplayRuntime() async {
        var events: [String] = []
        let lifecycle = ScreenRuntimeLifecycle(
            startDisplayRuntime: { events.append("display-start") },
            stopDisplayRuntime: { events.append("display-stop") }
        )

        lifecycle.start()
        await lifecycle.stop()

        #expect(events.contains("display-stop"))
    }

}

private func writeCurrentP4DescriptorFixture() throws -> URL {
    // Captured from the first 192 bytes of the current Screen ESP-IDF app image.
    let hex = "e907024f0e04f04fee0000001200000100c700000000000120000d404cb52d00"
        + "3254cdab000000000000000000000000302e312e373900000000000000000000"
        + "000000000000000000000000000000006c76676c5f64656d6f5f763900000000"
        + "0000000000000000000000000000000031363a33323a30320000000000000000"
        + "4175672031332032303236000000000076352e352e3500000000000000000000"
        + "0000000000000000000000000000000086791b41e31e23bd45e91c6fb88f093b"
    let image = try #require(dataFromHex(hex))
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("CurrentP4Descriptor-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let imageURL = directory.appendingPathComponent("lvgl_demo_v9.bin")
    try image.write(to: imageURL)
    return imageURL
}

struct MicImageFixture {
    let image: URL
    let manifestURL: URL
    let bytes = Data((0..<400).map { UInt8($0 % 251) })

    init(target: DeviceFirmwareTarget, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        image = directory.appendingPathComponent("update.bin")
        manifestURL = URL(fileURLWithPath: image.path + ".manifest.json")
        let manifest: [String: Any] = [
            "protocol": target == .tx ? "sv-tx-usb-ota-v1" : "sv-rx-uart-ota-v1",
            "product_id": target == .tx ? "AC710TX" : "AC710RX", "revision": 0x01020304,
            "image_size": bytes.count,
            "sha256": SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
            "image_crc16": Int(TXRXFirmwareImageInspector.crc16(bytes))]
        try bytes.write(to: image)
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
    }
}

private func dataFromHex(_ value: String) -> Data? {
    guard value.count.isMultiple(of: 2) else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(value.count / 2)
    var index = value.startIndex
    while index < value.endIndex {
        let next = value.index(index, offsetBy: 2)
        guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
        bytes.append(byte)
        index = next
    }
    return Data(bytes)
}

private final class OfflineFirmwareSessionStarter: FirmwareMaintenanceSessionStarter, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedAcquireCount = 0
    private var recordedRequests: [USBMaintenanceRequest] = []
    private var recordedDebugCommands: [String] = []

    var requests: [USBMaintenanceRequest] { lock.withLock { recordedRequests } }
    var debugCommands: [String] { lock.withLock { recordedDebugCommands } }

    var acquireCount: Int {
        lock.withLock { recordedAcquireCount }
    }

    func acquireFirmwareUpdateSession() -> any FirmwareMaintenanceSession {
        lock.withLock { recordedAcquireCount += 1 }
        return OfflineFirmwareSession(
            onRequest: { [self] request in lock.withLock { recordedRequests.append(request) } },
            onDebugCommand: { [self] command in lock.withLock { recordedDebugCommands.append(command) } })
    }
}

private final class OfflineFirmwareDeviceInspector: ScreenFirmwareDeviceInspector, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedInspectionCount = 0
    private let error: ScreenFirmwareDeviceInspectionError

    init(error: ScreenFirmwareDeviceInspectionError = .deviceNotReady) { self.error = error }

    var inspectionCount: Int { lock.withLock { recordedInspectionCount } }

    func inspectCurrentDevice() throws -> ScreenFirmwareDeviceObservation {
        lock.withLock { recordedInspectionCount += 1 }
        throw error
    }

    func queryRunningFirmwareVersion() throws -> String { throw error }
}

private struct OfflineFirmwareDeviceRestarter: ScreenFirmwareDeviceRestartPort {
    func restartCurrentDevice() {}
}

private final class OfflineFirmwareSession: FirmwareMaintenanceSession, @unchecked Sendable {
    let events: AsyncStream<FirmwareMaintenanceSessionEvent>
    private let continuation: AsyncStream<FirmwareMaintenanceSessionEvent>.Continuation
    private let onRequest: @Sendable (USBMaintenanceRequest) -> Void
    private let onDebugCommand: @Sendable (String) -> Void

    init(
        onRequest: @escaping @Sendable (USBMaintenanceRequest) -> Void,
        onDebugCommand: @escaping @Sendable (String) -> Void
    ) {
        let stream = AsyncStream<FirmwareMaintenanceSessionEvent>.makeStream()
        events = stream.stream
        continuation = stream.continuation
        self.onRequest = onRequest
        self.onDebugCommand = onDebugCommand
    }

    func send(_ request: USBMaintenanceRequest) {
        onRequest(request)
        continuation.yield(.disconnected(reason: "Offline test transport"))
    }
    func send(debugCommand: String) {
        onDebugCommand(debugCommand)
        continuation.yield(.disconnected(reason: "Offline test transport"))
    }
    func release() { continuation.finish() }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
