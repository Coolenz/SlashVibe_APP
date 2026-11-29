import AppKit
import CryptoKit
import Foundation
import SlashVibeDeviceProtocols

/// Best-effort website artwork, shared by host rather than duplicated in records.
public actor WebsiteFaviconLoader {
    private var pending: [String: Task<Data?, Never>] = [:]
    private var results: [String: (Date, Data?)] = [:]
    private let session: URLSession
    private let directory: URL

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration)
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.slashvibe.desktop/WebsiteFavicons", isDirectory: true)
    }

    static func iconURL(host: String) -> URL? {
        guard host.contains("."), !host.contains(" "),
              let url = URL(string: "https://\(host)/favicon.ico"),
              url.host == host, url.user == nil, url.password == nil,
              url.port == nil, url.path == "/favicon.ico", url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    public func load(host: String) async -> Data? {
        guard let url = Self.iconURL(host: host) else { return nil }
        if let (date, data) = results[host], Date().timeIntervalSince(date) < (data == nil ? 300 : 86400) { return data }
        if let task = pending[host] { return await task.value }
        let filename = SHA256.hash(data: Data(host.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(filename)
        let session = session
        let directory = directory
        let task = Task<Data?, Never> {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
               let modified = attributes[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) < 604800,
               let data = try? Data(contentsOf: file), NSImage(data: data) != nil { return data }
            do {
                var request = URLRequest(url: url)
                request.setValue("image/*", forHTTPHeaderField: "Accept")
                let (bytes, response) = try await session.bytes(for: request)
                guard let response = response as? HTTPURLResponse,
                      response.statusCode == 200, response.expectedContentLength <= 524288 else { return nil }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 524288 else { return nil }
                    data.append(byte)
                }
                guard NSImage(data: data) != nil else { return nil }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return data
            } catch { return nil } // Optional artwork must not interrupt dictation or hide the site name.
        }
        pending[host] = task
        let data = await task.value
        pending[host] = nil
        if results.count >= 128 { results.removeAll(keepingCapacity: true) }
        results[host] = (Date(), data)
        return data
    }
}
