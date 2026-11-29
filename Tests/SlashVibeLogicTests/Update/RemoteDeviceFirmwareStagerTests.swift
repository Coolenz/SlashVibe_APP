import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceClient

private final class StagerMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var payloads: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let payload = Self.payloads[url.absoluteString] else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private struct StagerManifestSource: UpdateManifestSource, Sendable {
    let manifest: UpdateManifest
    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest { manifest }
}

private func sha256Hex(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@Suite(.serialized)
struct RemoteDeviceFirmwareStagerTests {
    private static let txURL = URL(string: "https://download.slashvibe.ai/firmware/tx/tx-1.1.0.108.bin")!
    private static let rxURL = URL(string: "https://download.slashvibe.ai/firmware/rx/rx-1.0.0.38.bin")!
    private static let p4URL = URL(string: "https://download.slashvibe.ai/firmware/p4/p4-0.3.55.bin")!
    private static let assetsURL = URL(string: "https://download.slashvibe.ai/firmware/p4/ui-assets-1.1.0.bin")!

    private func stagingDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-stage-\(UUID().uuidString)", isDirectory: true)
        return url
    }

    private func makeStager(staging: URL) -> RemoteDeviceFirmwareStager {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StagerMockURLProtocol.self]
        return RemoteDeviceFirmwareStager(downloader: UpdatePackageDownloader(
            session: URLSession(configuration: configuration), stagingDirectory: staging))
    }

    /// After TX/RX staging, the synthesized sidecar must be accepted as is by the existing install checker.
    @Test
    func txStagingProducesInspectorAcceptedSidecar() async throws {
        let payload = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let sha = sha256Hex(of: payload)
        StagerMockURLProtocol.payloads[Self.txURL.absoluteString] = payload
        defer { StagerMockURLProtocol.payloads.removeAll() }

        let tx = TXFirmwareReleaseTarget(version: TXFirmwareVersion(string: "1.1.0.108")!,
                                         url: Self.txURL, sha256: sha, sizeBytes: Int64(payload.count))
        let set = DeviceFirmwareReleaseSet(id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
                                           p4: nil, tx: tx, rx: nil)
        let manifest = UpdateManifest(app: nil, deviceSets: [set])
        let staging = stagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }

        let progress = StagingProgressLog()
        let staged = try await makeStager(staging: staging).stage(
            targets: DeviceUpdatePlannedTargets(p4: nil, tx: tx, rx: nil),
            manifestSource: StagerManifestSource(manifest: manifest),
            appVersion: "0.3.6", channel: .prod,
            progress: { progress.append($0) })

        let files = try #require(staged[.tx])
        #expect(files.totalBytes == Int64(payload.count))
        #expect(files.assetsURL == nil)
        // End-to-end re-verification by the existing checker: all fields are synthesized from the on-disk files and the manifest source of truth, and any mismatch throws
        let artifact = try TXRXFirmwareImageInspector().inspect(target: .tx, imageURL: files.imageURL, manifestURL: files.manifestURL)
        #expect(artifact.metadata.revision == 16842860)
        #expect(artifact.metadata.version == "1.1.0.108")
        #expect(artifact.metadata.productID == "AC710TX")
        #expect(artifact.contents == payload)
        #expect(progress.values.last == Int64(payload.count))
    }

    @Test
    func p4StagingDownloadsImageAndAssetsPair() async throws {
        let image = Data(repeating: 0x11, count: 300)
        let assets = Data(repeating: 0x22, count: 200)
        StagerMockURLProtocol.payloads[Self.p4URL.absoluteString] = image
        StagerMockURLProtocol.payloads[Self.assetsURL.absoluteString] = assets
        defer { StagerMockURLProtocol.payloads.removeAll() }

        let p4 = P4FirmwareReleaseTarget(version: P4FirmwareVersion(string: "0.3.55")!,
                                         url: Self.p4URL, sha256: sha256Hex(of: image),
                                         sizeBytes: Int64(image.count),
                                         assets: UpdatePackageReference(url: Self.assetsURL, sha256: sha256Hex(of: assets), sizeBytes: Int64(assets.count)),
                                         requiresTxVersion: nil)
        let manifest = UpdateManifest(app: nil, deviceSets: [
            DeviceFirmwareReleaseSet(id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n", p4: p4, tx: nil, rx: nil)
        ])
        let staging = stagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }

        let progress = StagingProgressLog()
        let staged = try await makeStager(staging: staging).stage(
            targets: DeviceUpdatePlannedTargets(p4: p4, tx: nil, rx: nil),
            manifestSource: StagerManifestSource(manifest: manifest),
            appVersion: "0.3.6", channel: .prod,
            progress: { progress.append($0) })

        let files = try #require(staged[.p4])
        #expect(files.manifestURL == nil)
        #expect(files.assetsURL != nil)
        // P4 weight includes assets: image + resource bytes sum
        #expect(files.totalBytes == Int64(image.count + assets.count))
        #expect(progress.values.last == Int64(image.count + assets.count))
        // Cross-package progress is monotonic and never regresses
        #expect(progress.values == progress.values.sorted())
    }

    /// RX and TX share stageMic but have different product/protocol constants, and the real power-user manifest contains only RX.
    @Test
    func rxStagingProducesInspectorAcceptedSidecar() async throws {
        let payload = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        let sha = sha256Hex(of: payload)
        StagerMockURLProtocol.payloads[Self.rxURL.absoluteString] = payload
        defer { StagerMockURLProtocol.payloads.removeAll() }

        let rx = RXFirmwareReleaseTarget(version: RXFirmwareVersion(string: "1.0.0.38")!,
                                         url: Self.rxURL, sha256: sha, sizeBytes: Int64(payload.count),
                                         requiresTxVersion: nil)
        let set = DeviceFirmwareReleaseSet(id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
                                           p4: nil, tx: nil, rx: rx)
        let manifest = UpdateManifest(app: nil, deviceSets: [set])
        let staging = stagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }

        let staged = try await makeStager(staging: staging).stage(
            targets: DeviceUpdatePlannedTargets(p4: nil, tx: nil, rx: rx),
            manifestSource: StagerManifestSource(manifest: manifest),
            appVersion: "0.3.6", channel: .prod, progress: nil)

        let files = try #require(staged[.rx])
        let artifact = try TXRXFirmwareImageInspector().inspect(
            target: .rx, imageURL: files.imageURL, manifestURL: files.manifestURL)
        #expect(artifact.metadata.revision == 16777254)
        #expect(artifact.metadata.version == "1.0.0.38")
        #expect(artifact.metadata.productID == "AC710RX")
        #expect(artifact.contents == payload)
    }

    /// Multi-target (P4+assets and RX) staging: cross-package progress is based on the total bytes of the preceding packages, and is monotonic without regression.
    @Test
    func multiTargetStagingAccumulatesProgressAcrossPackages() async throws {
        let image = Data(repeating: 0x11, count: 300)
        let assets = Data(repeating: 0x22, count: 200)
        let rxPayload = Data(repeating: 0x33, count: 400)
        StagerMockURLProtocol.payloads[Self.p4URL.absoluteString] = image
        StagerMockURLProtocol.payloads[Self.assetsURL.absoluteString] = assets
        StagerMockURLProtocol.payloads[Self.rxURL.absoluteString] = rxPayload
        defer { StagerMockURLProtocol.payloads.removeAll() }

        let p4 = P4FirmwareReleaseTarget(version: P4FirmwareVersion(string: "0.3.60")!,
                                         url: Self.p4URL, sha256: sha256Hex(of: image),
                                         sizeBytes: Int64(image.count),
                                         assets: UpdatePackageReference(url: Self.assetsURL, sha256: sha256Hex(of: assets), sizeBytes: Int64(assets.count)),
                                         requiresTxVersion: nil)
        let rx = RXFirmwareReleaseTarget(version: RXFirmwareVersion(string: "1.0.0.38")!,
                                         url: Self.rxURL, sha256: sha256Hex(of: rxPayload),
                                         sizeBytes: Int64(rxPayload.count), requiresTxVersion: nil)
        let manifest = UpdateManifest(app: nil, deviceSets: [
            DeviceFirmwareReleaseSet(id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
                                     p4: p4, tx: nil, rx: rx)
        ])
        let staging = stagingDirectory()
        defer { try? FileManager.default.removeItem(at: staging) }

        let progress = StagingProgressLog()
        let staged = try await makeStager(staging: staging).stage(
            targets: DeviceUpdatePlannedTargets(p4: p4, tx: nil, rx: rx),
            manifestSource: StagerManifestSource(manifest: manifest),
            appVersion: "0.3.6", channel: .prod,
            progress: { progress.append($0) })

        #expect(staged[.p4]?.totalBytes == 500)
        #expect(staged[.rx]?.totalBytes == 400)
        #expect(progress.values.last == 900)
        #expect(progress.values == progress.values.sorted())
        // RX-stage progress must continue accumulating above the P4 total (500), not be re-reported from 0.
        let rxPhaseFirst = progress.values.first { $0 > 500 }
        #expect(rxPhaseFirst != nil)
    }
}

/// @Sendable progress collected across concurrency domains needs lock protection (strict concurrency forbids capturing a mutable array).
private final class StagingProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [Int64] = []
    func append(_ value: Int64) {
        lock.lock()
        collected.append(value)
        lock.unlock()
    }
    var values: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return collected
    }
}
