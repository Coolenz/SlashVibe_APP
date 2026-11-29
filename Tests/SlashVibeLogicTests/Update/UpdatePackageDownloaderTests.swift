import CryptoKit
import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain
import SlashVibeDeviceProtocols

private final class DownloaderMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var chunkedDelivery: (payload: Data, chunkSize: Int, delay: TimeInterval)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let handler = Self.handler {
            do {
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
            return
        }
        if let chunked = Self.chunkedDelivery {
            deliver(payload: chunked.payload, chunkSize: chunked.chunkSize, delay: chunked.delay)
            return
        }
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
    }

    /// Chunked delivery + inter-chunk delay: leaves an interruption window for the cancel case.
    private func deliver(payload: Data, chunkSize: Int, delay: TimeInterval) {
        let client = self.client
        let response = HTTPURLResponse(
            url: URL(string: "https://download.slashvibe.ai/firmware/rx/rx-1.0.0.38.bin")!,
            statusCode: 200, httpVersion: nil, headerFields: nil)!
        Thread.detachNewThread {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            var offset = 0
            while offset < payload.count {
                let end = min(offset + chunkSize, payload.count)
                client?.urlProtocol(self, didLoad: payload.subdata(in: offset..<end))
                offset = end
                Thread.sleep(forTimeInterval: delay)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private struct StubManifestSource: UpdateManifestSource, Sendable {
    let manifest: UpdateManifest

    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest {
        manifest
    }
}

private struct ThrowingManifestSource: UpdateManifestSource, Sendable {
    let error: any Error

    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest {
        throw error
    }
}

/// The progress callback is @Sendable; capturing a mutable array across concurrency domains would be rejected by strict concurrency — collect under a lock.
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []

    func append(_ value: Int64) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var all: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

@Suite(.serialized)
struct UpdatePackageDownloaderTests {
    private static let packageURL = URL(string: "https://download.slashvibe.ai/firmware/rx/rx-1.0.0.38.bin")!

    private func makePayload(byteCount: Int) -> Data {
        Data((0..<byteCount).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    }

    private func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeDownloader(staging: URL) -> UpdatePackageDownloader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloaderMockURLProtocol.self]
        return UpdatePackageDownloader(
            session: URLSession(configuration: configuration),
            stagingDirectory: staging
        )
    }

    private func makePackage(payload: Data) -> UpdatePackageReference {
        UpdatePackageReference(url: Self.packageURL, sha256: sha256Hex(of: payload), sizeBytes: Int64(payload.count))
    }

    private func manifestContaining(_ package: UpdatePackageReference) -> UpdateManifest {
        let rx = RXFirmwareReleaseTarget(
            version: RXFirmwareVersion(string: "1.0.0.38")!,
            url: package.url, sha256: package.sha256, sizeBytes: package.sizeBytes,
            requiresTxVersion: nil)
        let set = DeviceFirmwareReleaseSet(id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
                                           p4: nil, tx: nil, rx: rx)
        return UpdateManifest(app: nil, deviceSets: [set])
    }

    private func manifestSource(containing package: UpdatePackageReference?) -> UpdateManifestSource {
        guard let package else {
            return StubManifestSource(manifest: UpdateManifest(app: nil, deviceSets: []))
        }
        return StubManifestSource(manifest: manifestContaining(package))
    }

    private func okResponse(status: Int, contentRange: String? = nil) -> HTTPURLResponse {
        var headers = ["Accept-Ranges": "bytes"]
        if let contentRange { headers["Content-Range"] = contentRange }
        return HTTPURLResponse(url: Self.packageURL, statusCode: status, httpVersion: "HTTP/1.1",
                               headerFields: headers)!
    }

    @Test
    func fullDownloadVerifiesChecksumAndStoresContentAddressedFile() async throws {
        let payload = makePayload(byteCount: 200_000)
        let package = makePackage(payload: payload)
        DownloaderMockURLProtocol.handler = { _ in (self.okResponse(status: 200), payload) }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let reported = ProgressLog()
        let url = try await makeDownloader(staging: staging).download(
            package, manifestSource: manifestSource(containing: package),
            appVersion: "0.3.6", channel: .prod, progress: { reported.append($0) })

        #expect(url.lastPathComponent == package.sha256)
        #expect(try Data(contentsOf: url) == payload)
        #expect(reported.all.last == package.sizeBytes)
        #expect(reported.all.allSatisfy { (0...package.sizeBytes).contains($0) })
        #expect(!FileManager.default.fileExists(atPath: staging.appendingPathComponent("\(package.sha256).part").path))
    }

    @Test
    func resumesFromExistingPartWithRangeRequest() async throws {
        let payload = makePayload(byteCount: 150_000)
        let package = makePackage(payload: payload)
        let prefixLength = 66_000
        DownloaderMockURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=\(prefixLength)-")
            let suffix = payload.subdata(in: prefixLength..<payload.count)
            return (self.okResponse(status: 206, contentRange: "bytes \(prefixLength)-\(payload.count - 1)/\(payload.count)"), suffix)
        }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let partURL = staging.appendingPathComponent("\(package.sha256).part")
        try payload.prefix(prefixLength).write(to: partURL)

        let reported = ProgressLog()
        let url = try await makeDownloader(staging: staging).download(
            package, manifestSource: manifestSource(containing: package),
            appVersion: "0.3.6", channel: .prod, progress: { reported.append($0) })

        #expect(try Data(contentsOf: url) == payload)
        // Resume progress is reported from the breakpoint, not re-reported from 0
        #expect((reported.all.first ?? 0) > Int64(prefixLength) - 1)
    }

    @Test
    func checksumMismatchRemovesPartAndThrows() async throws {
        let expected = makePayload(byteCount: 80_000)
        let package = makePackage(payload: expected)
        let wrongPayload = makePayload(byteCount: 80_001)
        DownloaderMockURLProtocol.handler = { _ in (self.okResponse(status: 200), wrongPayload) }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        do {
            _ = try await makeDownloader(staging: staging).download(
                package, manifestSource: manifestSource(containing: package),
                appVersion: "0.3.6", channel: .prod)
            Issue.record("expected checksumMismatch")
        } catch let error as UpdatePackageDownloadError {
            guard case .checksumMismatch = error else {
                Issue.record("expected checksumMismatch, got \(error)")
                return
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
    }

    /// Withdrawal window: on re-checking the manifest there is no entry with the same URL+SHA256 → no transfer is initiated.
    @Test
    func recheckWithdrawnWhenEntryMissing() async throws {
        let payload = makePayload(byteCount: 1_000)
        let package = makePackage(payload: payload)
        DownloaderMockURLProtocol.handler = { _ in
            Issue.record("no network transfer may start for a withdrawn entry")
            return (self.okResponse(status: 200), payload)
        }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        do {
            _ = try await makeDownloader(staging: staging).download(
                package, manifestSource: manifestSource(containing: nil),
                appVersion: "0.3.6", channel: .prod)
            Issue.record("expected withdrawn")
        } catch let error as UpdatePackageDownloadError {
            #expect(error == .withdrawn(url: Self.packageURL))
        }
    }

    /// A completed file with the same SHA256 is already in the staging area: reuse it directly, without going over the network.
    @Test
    func existingFinalFileIsReusedWithoutNetwork() async throws {
        let payload = makePayload(byteCount: 1_000)
        let package = makePackage(payload: payload)
        DownloaderMockURLProtocol.handler = { _ in
            Issue.record("cached final file must skip network")
            return (self.okResponse(status: 200), payload)
        }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let finalURL = staging.appendingPathComponent(package.sha256)
        try payload.write(to: finalURL)

        let reported = ProgressLog()
        let url = try await makeDownloader(staging: staging).download(
            package, manifestSource: manifestSource(containing: package),
            appVersion: "0.3.6", channel: .prod, progress: { reported.append($0) })

        #expect(url == finalURL)
        #expect(reported.all == [package.sizeBytes])
    }

    /// Cancellation keeps the fragment: cancelling mid-download throws CancellationError, and the .part stays in the staging area for the next resume.
    @Test
    func cancellationKeepsPartFileForResume() async throws {
        let payload = makePayload(byteCount: 200_000)
        let package = makePackage(payload: payload)
        DownloaderMockURLProtocol.handler = nil
        DownloaderMockURLProtocol.chunkedDelivery = (payload, 16 * 1024, 0.05)

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let downloader = makeDownloader(staging: staging)
        let source = manifestSource(containing: package)
        let task = Task {
            try await downloader.download(package, manifestSource: source,
                                          appVersion: "0.3.6", channel: .prod)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
            let partURL = staging.appendingPathComponent("\(package.sha256).part")
            #expect(FileManager.default.fileExists(atPath: partURL.path))
            let size = try FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? Int64 ?? 0
            #expect(size >= 64 * 1024)   // at least one full chunk landed on disk
            #expect(size <= package.sizeBytes)
        }
        DownloaderMockURLProtocol.chunkedDelivery = nil
    }
}
