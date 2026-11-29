import CryptoKit
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Public package downloader (download.slashvibe.ai, anonymous URLSession).
/// Staging files are content-addressed: `Updates/<sha256>` for completed files, `<sha256>.part` for resumable partials;
/// cancelling keeps the partial for resume; after completion a streaming SHA256 check is enforced, and a mismatch deletes it.
public struct UpdatePackageDownloader: UpdatePackageDownloadPort {
    private let session: URLSession
    private let stagingDirectory: URL

    public init(
        session: URLSession = .shared,
        stagingDirectory: URL = UpdateStagingPaths.updatesDirectoryURL()
    ) {
        self.session = session
        self.stagingDirectory = stagingDirectory
    }

    /// Download entry. Before starting, re-fetch the manifest once and verify the entry is still present with the same SHA256 (withdrawal window);
    /// if the re-fetch fails (offline / server error), the download likewise does not start.
    public func download(
        _ package: UpdatePackageReference,
        manifestSource: UpdateManifestSource,
        appVersion: String,
        channel: UpdateChannel,
        progress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> URL {
        let manifest = try await manifestSource.fetchManifest(appVersion: appVersion, channel: channel)
        guard Self.isListed(package, in: manifest) else {
            throw UpdatePackageDownloadError.withdrawn(url: package.url)
        }
        return try await transfer(package, progress: progress)
    }

    public func removeStagedPackage(sha256: String) async throws {
        let fileManager = FileManager.default
        for name in [sha256, "\(sha256).part"] {
            let url = stagingDirectory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }

    /// Whether the manifest still contains an entry with the same URL and the same SHA256 (app entry + all combined targets, including P4 assets).
    static func isListed(_ package: UpdatePackageReference, in manifest: UpdateManifest) -> Bool {
        var references: [UpdatePackageReference] = []
        if let app = manifest.app {
            references.append(app.package)
        }
        for set in manifest.deviceSets {
            if let p4 = set.p4 {
                references.append(p4.package)
                if let assets = p4.assets {
                    references.append(assets)
                }
            }
            if let tx = set.tx {
                references.append(tx.package)
            }
            if let rx = set.rx {
                references.append(rx.package)
            }
        }
        return references.contains { $0.url == package.url && $0.sha256 == package.sha256 }
    }

    private func transfer(
        _ package: UpdatePackageReference,
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let partURL = stagingDirectory.appendingPathComponent("\(package.sha256).part")
        let finalURL = stagingDirectory.appendingPathComponent(package.sha256)

        // Reuse a content-addressed completed file directly: the file name is itself the SHA256 verification conclusion from when it was created.
        if fileManager.fileExists(atPath: finalURL.path) {
            progress?(package.sizeBytes)
            return finalURL
        }

        let resumedOffset = existingSize(of: partURL)
        var request = URLRequest(url: package.url)
        if resumedOffset > 0 {
            request.setValue("bytes=\(resumedOffset)-", forHTTPHeaderField: "Range")
        }

        let (bytes, rawResponse): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, rawResponse) = try await session.bytes(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        guard let response = rawResponse as? HTTPURLResponse else {
            throw UpdatePackageDownloadError.unexpectedResponse("non-HTTP response for \(package.url)")
        }

        guard (200..<300).contains(response.statusCode) else {
            throw UpdatePackageDownloadError.serverRejected(status: response.statusCode)
        }

        let bodyStart: Int64
        let appendToExisting: Bool
        if response.statusCode == 206 {
            guard let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
                  let declaredStart = Self.contentRangeStart(contentRange) else {
                throw UpdatePackageDownloadError.unexpectedResponse("206 without parseable Content-Range")
            }
            if declaredStart == resumedOffset {
                bodyStart = resumedOffset
                appendToExisting = true
            } else if declaredStart == 0 {
                bodyStart = 0
                appendToExisting = false
            } else {
                throw UpdatePackageDownloadError.unexpectedResponse(
                    "Content-Range start \(declaredStart) ≠ requested \(resumedOffset) and ≠ 0"
                )
            }
        } else {
            // A 200 means the server ignored Range, so rewrite the whole package.
            bodyStart = 0
            appendToExisting = false
        }

        if !appendToExisting {
            try? fileManager.removeItem(at: partURL)
            fileManager.createFile(atPath: partURL.path, contents: nil)
        }
        let fileHandle = try FileHandle(forWritingTo: partURL)
        defer { try? fileHandle.close() }
        if appendToExisting {
            try fileHandle.seekToEnd()
        }

        var hasher = SHA256()
        if appendToExisting {
            // The resumed hash must be fed from the start of the partial, with network bytes only supplying the second half.
            try Self.absorbFileBytes(into: &hasher, at: partURL)
        }

        var totalWritten = bodyStart
        var buffer = [UInt8]()
        buffer.reserveCapacity(Self.chunkByteCount)
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == Self.chunkByteCount {
                    if Task.isCancelled { throw CancellationError() }
                    totalWritten = try Self.flush(buffer, to: fileHandle, into: &hasher,
                                                  totalWritten: totalWritten, progress: progress)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty {
                totalWritten = try Self.flush(buffer, to: fileHandle, into: &hasher,
                                              totalWritten: totalWritten, progress: progress)
            }
        } catch is CancellationError {
            // The partial stays in place, and the next call resumes from the breakpoint.
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }

        let actual = Self.hexString(hasher.finalize())
        guard actual == package.sha256.lowercased() else {
            try? fileHandle.close()
            try? fileManager.removeItem(at: partURL)
            throw UpdatePackageDownloadError.checksumMismatch(
                expected: package.sha256, actual: actual, url: package.url)
        }

        try fileHandle.close()
        if fileManager.fileExists(atPath: finalURL.path) {
            try fileManager.removeItem(at: finalURL)
        }
        try fileManager.moveItem(at: partURL, to: finalURL)
        return finalURL
    }

    private static let chunkByteCount = 64 * 1024

    private func existingSize(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? Int64) ?? 0
    }

    /// `Content-Range: bytes <start>-<end>/<total>` → start.
    private static func contentRangeStart(_ value: String) -> Int64? {
        guard let range = value.range(of: #"^bytes \d+-"#, options: .regularExpression) else { return nil }
        let digits = value[range]
            .dropFirst("bytes ".count)
            .dropLast()   // trailing hyphen
        return Int64(digits)
    }

    private static func absorbFileBytes(into hasher: inout SHA256, at url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: chunkByteCount), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
    }

    private static func flush(
        _ buffer: [UInt8],
        to fileHandle: FileHandle,
        into hasher: inout SHA256,
        totalWritten: Int64,
        progress: (@Sendable (Int64) -> Void)?
    ) throws -> Int64 {
        let data = Data(buffer)
        hasher.update(data: data)
        try fileHandle.write(contentsOf: data)
        let updated = totalWritten + Int64(data.count)
        progress?(updated)
        return updated
    }

    static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
