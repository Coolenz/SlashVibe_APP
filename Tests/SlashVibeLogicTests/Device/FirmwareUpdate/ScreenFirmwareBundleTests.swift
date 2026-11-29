import CryptoKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore
@testable import SlashVibeDeviceClient
@testable import SlashVibeDeviceProtocols

@Suite
struct ScreenFirmwareBundleTests {
    @Test
    func rejectedBeginWithConfirmedEmptyTargetAllowsRetryWithoutReplayingEnd() async throws {
        let fixture = try BundleFixture(mode: .rejectResources, emptyTarget: true)
        defer { fixture.removeJournal() }
        for attempt in 1...2 {
            await #expect(throws: (any Error).self) {
                try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets)
            }
            #expect(try await fixture.journal.load() == nil)
            #expect(await fixture.coordinator.snapshot().failure?.requiresReconciliation == false)
            #expect(await fixture.provider.acquires == attempt)
        }
        #expect(!(await fixture.device.requests).contains { $0.operation == .screenEnd })
    }

    @Test(arguments: [USBMaintenanceOperation.resourceBegin, .resourceData, .resourceEnd, .screenBegin, .screenData, .screenStatus, .screenEnd],
          ["timeout", "disconnect", "reject", "writeFailure"])
    func faultsAfterBundleReservationKeepRecoveryEvidence(stage: USBMaintenanceOperation, failure: String) async throws {
        let fixture = try BundleFixture(faultOperation: stage, faultKind: failure)
        defer { fixture.removeJournal() }
        await #expect(throws: (any Error).self) { try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets) }
        let requests = await fixture.device.requests
        let pending = try #require(try await fixture.journal.load())
        #expect(pending.bundle?.activationEndAttempted == (stage == .screenEnd))
        #expect(await fixture.coordinator.snapshot().failure?.requiresReconciliation == true)
        #expect(requests.last?.operation == stage)
        #expect(requests.filter { $0.operation == .screenEnd }.count == (stage == .screenEnd ? 1 : 0))
        #expect(requests.filter { $0.operation == .screenAbort }.count == 1)
        #expect(!requests.contains { $0.operation == .resourceAbort })
        #expect(requests.first?.operation == .capabilities)
        #expect(requests.dropFirst().first?.operation == .screenAbort)
        #expect(await fixture.device.releases == 1)
        await #expect(throws: (any Error).self) { try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets) }
        #expect(await fixture.provider.acquires == 1)
        #expect(await fixture.device.requests.count == requests.count)
    }

    /// The golden bytes of the descriptor and the bundle ID are the ui-assets-ota-v1 golden vectors; address 5 reuses the same layout.
    /// Vectors live in `Tests/Fixtures/FirmwareUpdate/`, outside the synced group; paths are resolved from the repository checkout location.
    @Test
    func matchesFrozenArchDescriptorBytesAndBundleIdentity() throws {
        let url = fixtureURL(named: "ui-assets-ota-v1-vectors.json")
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let fixtures = try #require(json["fixtures"] as? [[String: Any]])
        #expect(fixtures.count == 4)
        for fixture in fixtures {
            let input = try #require(fixture["input"] as? [String: Any])
            let assets = ScreenUIAssetMetadata(byteCount: try #require(input["asset_size"] as? Int),
                sha256: try #require(input["asset_sha256"] as? String), schema: 1,
                packVersion: try #require(input["pack_version"] as? String))
            let image = ScreenFirmwareImageMetadata(url: URL(fileURLWithPath: "/golden"), displayName: "golden",
                projectName: "lvgl_demo_v9", version: "0.3.54", buildDate: "",
                byteCount: try #require(input["app_size"] as? Int),
                sha256: try #require(input["app_sha256"] as? String),
                elfSHA256: try #require(input["app_elf_sha256"] as? String))
            let profile = try #require(input["hardware_profile"] as? String)
            let descriptor = try ScreenUIResourceBundleCodec.descriptor(image: image, assets: assets, profile: profile)
            #expect(descriptor.count == ScreenUIResourceBundleCodec.descriptorLength)
            #expect(ScreenUIAssetImageInspector.hex(descriptor) == fixture["begin_payload_hex"] as? String)
            #expect(ScreenUIResourceBundleCodec.identity(resourceBytes: assets.byteCount, payload: descriptor) == fixture["bundle_id"] as? String)
            let begin = try USBMaintenanceRequest(
                operation: .resourceBegin, sequence: 0x1234, argument: UInt32(assets.byteCount), payload: descriptor)
            // Right after BEGIN's request header comes the descriptor: operation 0x60, sequence number, length, then 192 bytes.
            #expect(Array(begin.encoded().prefix(4))
                == [0x60, 0x34, 0x12, UInt8(truncatingIfNeeded: assets.byteCount)])
        }
    }

    @Test
    func legacyJournalRemainsReadableWithoutBoard() throws {
        let image = bundleImage()
        let original = ScreenFirmwareBundleActivation(bundleID: String(repeating: "ab", count: 32),
            resources: try ScreenUIAssetImageInspector.validate(bundlePack()).metadata,
            targetAssetsPartition: "ui_assets_1", originalRunningPartition: "ota_0",
            originalConfiguredPartition: "ota_0", originalELFSHA256: String(repeating: "cd", count: 32),
            appELFSHA256: try #require(image.metadata.elfSHA256))
        let encoded = try JSONEncoder().encode(original)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("hardwareProfile"))
        #expect(try JSONDecoder().decode(ScreenFirmwareBundleActivation.self, from: encoded) == original)
    }

    @Test(arguments: ["0.3.54", "0.3.55"])
    func newResourcesCannotBypassAppVersionGate(running: String) async throws {
        let fixture = try BundleFixture(runningVersion: running)
        defer { fixture.removeJournal() }
        await #expect(throws: ScreenFirmwareUpdateError.self) {
            try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets)
        }
        #expect(await fixture.provider.acquires == 0)
        #expect(await fixture.device.requests.isEmpty)
        #expect(try await fixture.journal.load() == nil)
        #expect(await fixture.coordinator.snapshot().failure?.requiresReconciliation == false)
    }

    @Test(arguments: ["real_v4_boe_3_97_no_small", "real_v6_boe_3_97_no_small"])
    func writesResourcesBeforeAppWithOneLeaseAndDurableBarriers(board: String) async throws {
        let fixture = try BundleFixture(board: board)
        defer { fixture.removeJournal() }
        let record = try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets)
        let requests = await fixture.device.requests
        let types = requests.map(\.operation)
        #expect(await fixture.provider.acquires == 1)
        // Capability query, clear leftover sessions, read resource state, and only then start the resource transaction; the app comes only after resource verification passes.
        #expect(types.prefix(4) == [.capabilities, .screenAbort, .resourceStatus, .resourceBegin])
        #expect(try #require(types.firstIndex(of: .resourceEnd)) < #require(types.firstIndex(of: .screenBegin)))
        #expect(types.filter { $0 == .screenEnd }.count == 1)
        #expect(await fixture.device.resourceBytes == fixture.assets.contents)
        #expect(await fixture.device.appBytes == fixture.image.contents)
        #expect(record.bundle?.activationEndAttempted == true)
        #expect(record.bundle?.hardwareProfile == board)
        let begin = try #require(requests.first { $0.operation == .resourceBegin })
        #expect(String(bytes: begin.payload[144..<176].prefix { $0 != 0 }, encoding: .utf8) == board)
        #expect(try await fixture.journal.load() == record)
        #expect(await fixture.device.journalBeforeBegin)
        #expect(await fixture.device.journalBeforeEnd)
        #expect(await fixture.device.releases == 1)
        #expect(await fixture.coordinator.snapshot().phase == .awaitingReconciliation)
        await #expect(throws: (any Error).self) {
            try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets)
        }
        #expect(await fixture.provider.acquires == 1)

        // A board type not in the supported list (empty/unknown) is rejected before the resource transaction starts, writing no bytes and leaving no record.
        for unsupportedBoard in ["", "real_v99"] {
            let unsupported = try BundleFixture(board: unsupportedBoard)
            defer { unsupported.removeJournal() }
            await #expect(throws: (any Error).self) {
                try await unsupported.coordinator.install(image: unsupported.image, assets: unsupported.assets)
            }
            #expect(await unsupported.device.requests.map(\.operation) == [.capabilities, .screenAbort])
            #expect(try await unsupported.journal.load() == nil)
            #expect(await unsupported.device.appBytes.isEmpty)
            #expect(await unsupported.device.resourceBytes.isEmpty)
        }
    }

    @Test(arguments: [BundleDevice.Mode.unsupported, .wrongLayout, .rejectResources, .wrongResourceIdentity, .disconnectResources, .endTimeout],
          ["real_v4_boe_3_97_no_small", "real_v6_boe_3_97_no_small"])
    fileprivate func failuresDoNotFallbackOrReplayAndRetainAdmittedJournal(_ mode: BundleDevice.Mode, board: String) async throws {
        let fixture = try BundleFixture(mode: mode, board: board)
        defer { fixture.removeJournal() }
        await #expect(throws: (any Error).self) {
            try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets)
        }
        let types = await fixture.device.requests.map(\.operation)
        let pending = try await fixture.journal.load()
        if mode == .unsupported || mode == .wrongLayout {
            #expect(types == [.capabilities, .screenAbort])
            #expect(pending == nil)
        } else {
            #expect(pending?.bundle != nil)
            #expect(await fixture.coordinator.snapshot().failure?.requiresReconciliation == true)
            #expect(types.filter { $0 == .resourceBegin }.count == 1)
            if mode == .endTimeout {
                #expect(types.filter { $0 == .screenEnd }.count == 1)
                #expect(pending?.bundle?.activationEndAttempted == true)
            } else {
                #expect(!types.contains(.screenBegin) && !types.contains(.screenEnd))
                #expect(pending?.bundle?.activationEndAttempted == false)
            }
        }
        #expect(await fixture.device.releases == 1)
    }

    @Test
    func journalFailurePreventsResourceBegin() async throws {
        let device = BundleDevice()
        let transfer = ScreenFirmwareMaintenanceTransfer(provider: device, configuration: .init(responseTimeout: .milliseconds(200)))
        let image = bundleImage(), assets = try ScreenUIAssetImageInspector.validate(bundlePack())
        await #expect(throws: BundleTestError.journal) {
            try await transfer.prepareBundle(image: image, assets: assets, original: originalObservation(),
                beforeBegin: { _, _ in throw BundleTestError.journal }, progress: { _ in })
        }
        #expect(await device.requests.map(\.operation) == [.capabilities, .screenAbort, .resourceStatus])
        await transfer.release()
    }

    @Test(arguments: ["missing", "digest", "elf", "not_ready", "persistent"])
    func incompleteBundleEvidenceCannotResolveJournal(_ defect: String) async throws {
        let fixture = try BundleFixture()
        defer { fixture.removeJournal() }
        let record = try await fixture.coordinator.install(image: fixture.image, assets: fixture.assets)
        let bundle = try #require(record.bundle)
        let goodAssets = ScreenUIAssetObservation(partition: "ui_assets_1", byteCount: fixture.assets.metadata.byteCount,
            sha256: defect == "digest" ? String(repeating: "0", count: 64) : fixture.assets.metadata.sha256,
            schema: 1, packVersion: "1.1.0", ready: defect != "not_ready", verified: true, bundleID: bundle.bundleID)
        let slot = ScreenUIOTASlotObservation(slot: "ota_1", phase: "app_prepared", bundleID: bundle.bundleID,
            appSHA256: record.imageSHA256, assetSHA256: bundle.resources.sha256, assetByteCount: bundle.resources.byteCount)
        let bad = ScreenFirmwareDeviceObservation(bindingGeneration: .init(rawValue: 4), applicationName: "lvgl_demo_v9",
            version: fixture.image.metadata.version, runningPartition: "ota_1", configuredPartition: "ota_1",
            health: .init(state: "valid", pendingVerify: false),
            elfSHA256: defect == "elf" ? nil : fixture.image.metadata.elfSHA256,
            uiAssets: defect == "missing" ? nil : goodAssets, uiOTASlots: defect == "persistent" ? nil : [slot])
        let activation = ScreenFirmwareActivationCoordinator(journal: fixture.journal, endSender: fixture.transfer,
            currentScreenEndpoint: { bundleEndpoint() })
        await #expect(throws: (any Error).self) { try await activation.reconcile(observation: bad) }
        #expect(try await fixture.journal.load() == record)
        let good = ScreenFirmwareDeviceObservation(bindingGeneration: .init(rawValue: 4), applicationName: "lvgl_demo_v9",
            version: fixture.image.metadata.version, runningPartition: "ota_1", configuredPartition: "ota_1",
            health: .init(state: "valid", pendingVerify: false), elfSHA256: fixture.image.metadata.elfSHA256,
            uiAssets: .init(partition: "ui_assets_1", byteCount: bundle.resources.byteCount,
                sha256: bundle.resources.sha256, schema: 1, packVersion: "1.1.0", ready: true, verified: true, bundleID: bundle.bundleID),
            uiOTASlots: [slot])
        _ = try await activation.reconcile(observation: good)
        #expect(try await fixture.journal.load() == nil)
    }

    /// When the ACK of the resource END comes back, the device may still be verifying: re-read the resource state within the deadline; once it leaves verifying, verified continues with the app upgrade,
    /// failed is handled as inconsistent resource evidence, and staying in verifying forever times out.
    @Test(arguments: [
        ("verified after verification", UInt8(3), "verified"),
        ("failed after verification", UInt8(4), "inconsistent"),
        ("stuck in verifying", UInt8(2), "timeout"),
    ])
    func resourceStatusAfterEndIsRereadUntilItLeavesVerifying(
        _ label: String, finalState: UInt8, outcome: String
    ) async throws {
        let device = BundleDevice(verifyingStatusReads: 1, afterVerificationState: finalState)
        let transfer = ScreenFirmwareMaintenanceTransfer(provider: device, configuration: .init(responseTimeout: .milliseconds(400)))
        let image = bundleImage(), assets = try ScreenUIAssetImageInspector.validate(bundlePack())
        let install = { try await transfer.prepareBundle(image: image, assets: assets, original: originalObservation(),
            beforeBegin: { target, bundle in
                ScreenFirmwareActivationRecord(operationID: UUID(), imageSHA256: image.metadata.sha256,
                    imageProjectName: image.metadata.projectName, imageVersion: image.metadata.version,
                    imageByteCount: image.metadata.byteCount, targetPartition: target, createdAt: Date(), bundle: bundle)
            }, progress: { _ in }) }
        if outcome == "verified" {
            _ = try await install()
            #expect(await device.requests.filter { $0.operation == .resourceStatus }.count == 3)
        } else if outcome == "timeout" {
            await #expect(throws: ScreenFirmwareMaintenanceTransferError.responseTimeout, "\(label)") {
                try await install()
            }
            #expect(!(await device.requests).contains { $0.operation == .screenBegin })
        } else {
            await #expect(throws: ScreenUIAssetError.inconsistentDevice("resource verification did not match the bundle"), "\(label)") {
                try await install()
            }
            #expect(!(await device.requests).contains { $0.operation == .screenBegin })
        }
        await transfer.release()
    }

    @Test
    func packPreflightRejectsCorruptAndTrailingBytes() throws {
        let valid = bundlePack()
        #expect(try ScreenUIAssetImageInspector.validate(valid).metadata.packVersion == "1.1.0")
        var corrupt = valid; corrupt[200] ^= 1
        #expect(throws: (any Error).self) { try ScreenUIAssetImageInspector.validate(corrupt) }
        #expect(throws: (any Error).self) { try ScreenUIAssetImageInspector.validate(valid + Data([0])) }
        var badVersion = bundlePack(version: "1234567890123456")
        #expect(throws: (any Error).self) { try ScreenUIAssetImageInspector.validate(badVersion) }
        badVersion = bundlePack(version: "bad version")
        #expect(throws: (any Error).self) { try ScreenUIAssetImageInspector.validate(badVersion) }
    }

    @Test
    func controlPreflightIncludesResourcesWithoutAcquiringCDC() async throws {
        let fixture = try BundleFixture()
        defer { fixture.removeJournal() }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("sv-assets-\(UUID()).bin")
        defer { try? FileManager.default.removeItem(at: path) }
        try fixture.assets.contents.write(to: path)
        let handler = ScreenFirmwareUpdateControlHandler(coordinator: fixture.coordinator,
            imageInspector: BundleImageInspector(image: fixture.image), assetsInspector: ScreenUIAssetImageInspector())
        let response = await handler.handle(.init(id: UUID(), command: .preflight, path: "/app.bin", assetsPath: path.path))
        #expect(response.ok && response.resources == fixture.assets.metadata)
        #expect(response.image?.elfSHA256 == fixture.image.metadata.elfSHA256)
        #expect(await fixture.provider.acquires == 0)
        let rejected = await handler.handle(.init(id: UUID(), command: .inspect, assetsPath: path.path))
        #expect(!rejected.ok && rejected.error?.code == "invalid_request")
    }
}

private enum BundleTestError: Error { case journal, write }
private struct BundleImageInspector: ScreenFirmwareImageInspector {
    let image: ScreenFirmwareImageArtifact
    func inspectImage(at url: URL) throws -> ScreenFirmwareImageArtifact { image }
}
private struct BundleInspector: ScreenFirmwareDeviceInspector {
    let version: String
    var emptyTarget = false
    func queryRunningFirmwareVersion() async throws -> String { version }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        originalObservation(version: version, emptyTarget: emptyTarget)
    }
}
actor BundleStarter: FirmwareMaintenanceSessionStarter {
    let device: BundleDevice
    var acquires = 0
    init(_ device: BundleDevice) { self.device = device }
    func acquireFirmwareUpdateSession() -> any FirmwareMaintenanceSession {
        acquires += 1
        return device.session
    }
}

/// Answers an app upgrade with resources per firmware semantics: the resource transaction branch of `usb_ota_binary_adapter.c` and the Screen OTA branch.
actor BundleDevice: FirmwareMaintenanceSessionStarter {
    enum Mode: Sendable { case success, unsupported, wrongLayout, rejectResources, wrongResourceIdentity, disconnectResources, endTimeout }

    nonisolated let session = MaintenanceSessionDouble()
    private let mode: Mode
    private let board: String
    private let faultOperation: USBMaintenanceOperation?
    private let faultKind: String
    private let journal: ScreenFirmwareActivationJournal?
    private let verifyingStatusReads: Int
    /// The state the resource state finally stays in after resource verification ends; nil means verified.
    private let afterVerificationState: UInt8?
    private var statusReadsAfterVerification = 0
    private(set) var resourceBytes = Data(), appBytes = Data()
    private var resourceSize = 0, appSize = 0
    private var bundleID = Data()
    private var resourcesVerified = false
    private(set) var journalBeforeBegin = false, journalBeforeEnd = false

    var requests: [USBMaintenanceRequest] { session.requests }
    var releases: Int { session.releaseCount }

    init(mode: Mode = .success, journal: ScreenFirmwareActivationJournal? = nil,
         faultOperation: USBMaintenanceOperation? = nil, faultKind: String = "disconnect",
         board: String = "real_v4_boe_3_97_no_small", verifyingStatusReads: Int = 0,
         afterVerificationState: UInt8? = nil) {
        self.mode = mode; self.journal = journal; self.faultOperation = faultOperation
        self.faultKind = faultKind; self.board = board; self.verifyingStatusReads = verifyingStatusReads
        self.afterVerificationState = afterVerificationState
        session.responder = { [self] request, _ in try await respond(to: request) }
    }

    func acquireFirmwareUpdateSession() -> any FirmwareMaintenanceSession { session }

    func respond(to request: USBMaintenanceRequest) async throws -> [FirmwareMaintenanceSessionEvent] {
        if request.operation == faultOperation {
            switch faultKind {
            case "disconnect": return [.disconnected(reason: "power lost")]
            case "reject": return [.result(.rejection(for: request, "flash failed"))]
            case "writeFailure": throw BundleTestError.write
            default: return []
            }
        }
        switch request.operation {
        case .capabilities:
            let layout = mode == .unsupported ? nil : USBMaintenanceResourceLayout(
                schema: 1, assetSlotByteCount: 0x380000, appSlotByteCount: 0x300000,
                layoutSHA256: mode == .wrongLayout ? String(repeating: "0", count: 64) : ScreenUIResourceBundleCodec.layout,
                profile: board)
            return [.result(.capabilities(for: request, flags: screenApplicationCapabilities | 0x08, resources: layout))]
        case .resourceStatus:
            let reported = resourcesVerified && mode == .wrongResourceIdentity
                ? Data(repeating: 0, count: 32) : bundleID
            var state = resourcesVerified ? USBResourceTransactionStatus.verifiedState : USBResourceTransactionStatus.idleState
            if resourcesVerified, let afterVerificationState, statusReadsAfterVerification < verifyingStatusReads {
                statusReadsAfterVerification += 1
                state = USBResourceTransactionStatus.verifyingState
            } else if resourcesVerified, let afterVerificationState {
                state = afterVerificationState
            }
            return [.result(.resources(for: request, state: state, accepted: UInt32(resourceBytes.count),
                durable: UInt32(resourceBytes.count), expected: UInt32(resourceSize),
                bundleID: resourceSize == 0 ? nil : reported))]
        case .resourceBegin:
            let record = try await journal?.load()
            journalBeforeBegin = record?.bundle?.activationEndAttempted == false
            resourceSize = Int(request.argument)
            appSize = Int(request.payload[8]) | Int(request.payload[9]) << 8 | Int(request.payload[10]) << 16 | Int(request.payload[11]) << 24
            var identity = Data([UInt8(truncatingIfNeeded: resourceSize), UInt8(truncatingIfNeeded: resourceSize >> 8),
                                 UInt8(truncatingIfNeeded: resourceSize >> 16), UInt8(truncatingIfNeeded: resourceSize >> 24)])
            identity.append(request.payload)
            bundleID = Data(SHA256.hash(data: identity))
            if mode == .rejectResources { return [.result(.rejection(for: request, "erase failed"))] }
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        case .resourceData:
            #expect(Int(request.argument) == resourceBytes.count)
            #expect(request.payload.count <= 512)
            resourceBytes.append(request.payload)
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        case .resourceEnd:
            if mode == .disconnectResources { return [.disconnected(reason: "test")] }
            #expect(request.argument == 0 && request.payload.isEmpty)
            #expect(resourceBytes.count == resourceSize)
            resourcesVerified = true
            return [.result(.acknowledgement(for: request, argument: UInt32(resourceSize), acceptedLength: 0))]
        case .screenBegin:
            #expect(resourcesVerified)
            #expect(Int(request.argument) == appSize)
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        case .screenData:
            #expect(Int(request.argument) == appBytes.count)
            appBytes.append(request.payload)
            return [.result(.acknowledgement(for: request, argument: request.argument))]
        case .screenStatus:
            return [.result(.screenStatus(for: request, written: UInt32(appBytes.count), expected: UInt32(appSize)))]
        case .screenEnd:
            journalBeforeEnd = try await journal?.load()?.bundle?.activationEndAttempted == true
            if mode == .endTimeout { return [] }
            return [
                .result(.acknowledgement(for: request, argument: UInt32(appSize), acceptedLength: 0)),
                .result(.screenDone(for: request, written: UInt32(appSize))),
            ]
        case .screenAbort:
            return [.result(.acknowledgement(for: request, argument: 0, acceptedLength: 0))]
        case .resourceAbort:
            Issue.record("Bundle must not abort a resource transaction on its own")
            return []
        default:
            Issue.record("Unexpected microphone request in P4 bundle transfer")
            return []
        }
    }
}

struct BundleFixture {
    let directory: URL
    let journal: ScreenFirmwareActivationJournal
    let device: BundleDevice
    let provider: BundleStarter
    let transfer: ScreenFirmwareMaintenanceTransfer
    let coordinator: ScreenFirmwareUpdateCoordinator
    let image: ScreenFirmwareImageArtifact
    let assets: ScreenUIAssetArtifact

    init(mode: BundleDevice.Mode = .success, runningVersion: String = "0.3.53",
         board: String = "real_v4_boe_3_97_no_small",
         faultOperation: USBMaintenanceOperation? = nil, faultKind: String = "disconnect", emptyTarget: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sv-bundle-\(UUID())")
        journal = ScreenFirmwareActivationJournal(fileURL: directory.appendingPathComponent("journal.json"))
        device = BundleDevice(mode: mode, journal: journal, faultOperation: faultOperation, faultKind: faultKind, board: board)
        provider = BundleStarter(device)
        transfer = ScreenFirmwareMaintenanceTransfer(provider: provider, configuration: .init(responseTimeout: .milliseconds(200)))
        coordinator = ScreenFirmwareUpdateCoordinator(transfer: transfer, deviceInspector: BundleInspector(version: runningVersion, emptyTarget: emptyTarget),
            activationJournal: journal, currentScreenEndpoint: { bundleEndpoint() },
            activationReconciliationDelayNanoseconds: 1_000_000,
            sleep: { _ in })
        image = bundleImage()
        assets = try ScreenUIAssetImageInspector.validate(bundlePack())
    }
    func removeJournal() { try? FileManager.default.removeItem(at: directory) }
}

private func originalObservation(version: String = "0.3.53", emptyTarget: Bool = false) -> ScreenFirmwareDeviceObservation {
    .init(bindingGeneration: .init(rawValue: 4), applicationName: "lvgl_demo_v9", version: version,
          runningPartition: "ota_0", configuredPartition: "ota_0", health: .init(state: "valid", pendingVerify: false),
          elfSHA256: String(repeating: "ab", count: 32), uiOTASlots: emptyTarget ? [
            .init(slot: "ota_1", phase: "none", bundleID: nil, appSHA256: nil,
                  assetSHA256: nil, assetByteCount: 0)
          ] : nil)
}
/// `Tests/Fixtures/FirmwareUpdate/<fileName>`; the path is resolved from the repository checkout location and is not a bundle resource.
private func fixtureURL(named fileName: String) -> URL {
    URL(fileURLWithPath: #filePath)
        // Tests/SlashVibeLogicTests/Device/FirmwareUpdate/<this file>: five levels up is the repository root
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Tests", isDirectory: true)
        .appendingPathComponent("Fixtures", isDirectory: true)
        .appendingPathComponent("FirmwareUpdate", isDirectory: true)
        .appendingPathComponent(fileName)
}

private func bundleEndpoint() -> DeviceEndpointSnapshot {
    .init(descriptor: .init(logicalEndpointID: .init(rawValue: "primary-screen"), role: .screen),
          bindingGeneration: .init(rawValue: 4), status: .ready)
}
private func bundleImage() -> ScreenFirmwareImageArtifact {
    var data = Data(repeating: 0, count: 700)
    data[0] = 0xe9; data[1] = 1; data[12] = 0x12
    putU32(0xabcd5432, into: &data, at: 32)
    data.replaceSubrange(48..<54, with: "0.3.54".utf8)
    data.replaceSubrange(80..<92, with: "lvgl_demo_v9".utf8)
    data.replaceSubrange(176..<208, with: Data(repeating: 0x12, count: 32))
    return .init(metadata: .init(url: URL(fileURLWithPath: "/unused.bin"), displayName: "screen.bin",
        projectName: "lvgl_demo_v9", version: "0.3.54", buildDate: "", byteCount: data.count,
        sha256: ScreenUIAssetImageInspector.hex(SHA256.hash(data: data)), elfSHA256: String(repeating: "12", count: 32)), contents: data)
}
private func bundlePack(version: String = "1.1.0") -> Data {
    var data = Data(repeating: 0, count: 172)
    data.replaceSubrange(0..<4, with: "MMAP".utf8)
    putU32(0x10000, into: &data, at: 4); putU32(16, into: &data, at: 8); putU32(5, into: &data, at: 12)
    for (index, size) in [16,24,26,32,0].enumerated() {
        let row = 32 + index * 28
        let name = size == 0 ? "manifest.txt" : "cjk\(size).bin"
        data.replaceSubrange(row..<(row + name.utf8.count), with: name.utf8)
        putU32(UInt32(data.count - 172), into: &data, at: row + 20)
        var file = Data()
        if size == 0 { file = Data("SVUI1\nschema=1\npack_version=\(version)\nsizes=16,24,26,32\n".utf8) }
        else {
            file = Data(repeating: 0, count: 48); putU32(48, into: &file, at: 0)
            file.replaceSubrange(4..<8, with: "head".utf8); putU32(1, into: &file, at: 8)
            file[12] = 3; file[14] = UInt8(size)
            for tag in ["cmap", "loca", "glyf"] { appendU32(8, to: &file); file.append(contentsOf: tag.utf8) }
        }
        putU32(UInt32(file.count), into: &data, at: row + 16)
        data.append(contentsOf: [0x5a,0x5a]); data.append(file)
    }
    putU32(UInt32(data.count - 32), into: &data, at: 20)
    putU32(data.dropFirst(32).reduce(0) { $0 &+ UInt32($1) } & 0xffff, into: &data, at: 16)
    return data
}
private func putU32(_ value: UInt32, into data: inout Data, at offset: Int) {
    for index in 0..<4 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}
private func appendU32(_ value: UInt32, to data: inout Data) {
    for index in 0..<4 { data.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
}
