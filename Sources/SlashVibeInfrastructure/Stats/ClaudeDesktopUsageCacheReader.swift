import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import CryptoKit
import libzstd
import zlib

/// Reads the official usage responses already cached by Desktop, without opening a database, requesting an endpoint, or reading login credentials.
public struct ClaudeDesktopUsageCacheReader: Sendable {
    enum Failure: Error { case unavailable, invalidData }
    private let directory: URL
    private let historyURL: URL
    private let readOverride: (@Sendable () async throws -> AgentQuotaSnapshot)?
    private let scopeOverride: (@Sendable () throws -> String?)?

    struct Observation: Sendable {
        let snapshot: AgentQuotaSnapshot
        let scope: String?
    }

    public init(desktopDirectory: URL) {
        directory = desktopDirectory.appendingPathComponent("Cache/Cache_Data")
        historyURL = desktopDirectory.appendingPathComponent("plan-usage-history.json")
        readOverride = nil
        scopeOverride = nil
    }

    init(
        read: @escaping @Sendable () async throws -> AgentQuotaSnapshot,
        scope: @escaping @Sendable () throws -> String? = { nil }
    ) {
        directory = URL(fileURLWithPath: "/")
        historyURL = directory
        readOverride = read
        scopeOverride = scope
    }

    public func read() async throws -> AgentQuotaSnapshot {
        try await readObservation().snapshot
    }

    func currentScope() throws -> String? {
        if let scopeOverride { return try scopeOverride() }
        return scope(for: try Self.latestOrganization(historyURL, now: Date()))
    }

    private func scope(for organization: String) -> String {
        let identity = directory.standardizedFileURL.path + "\n" + organization
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func readObservation() async throws -> Observation {
        if let readOverride {
            return try await Observation(snapshot: readOverride(), scope: currentScope())
        }
        let now = Date()
        let organization = try Self.latestOrganization(historyURL, now: now)
        let files = try Self.candidateFiles(in: directory)
        var newest: Entry?
        for url in files {
            try Task.checkCancellation()
            // Read the fixed header and URL first; response bodies of other requests do not enter parsing.
            guard let file = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? file.close() }
            guard let header = try? file.read(upToCount: 24), header.count == 24,
                  Self.integer(header, at: 0, bytes: 8) == 0xfcfb6d1ba7725c30,
                  let length = Self.integer(header, at: 12, bytes: 4), length <= 2048,
                  let key = try? file.read(upToCount: Int(length)), key.count == Int(length),
                  Self.organization(from: key) == organization,
                  let tail = try? file.read(upToCount: 131_073), tail.count <= 131_072 else { continue }
            guard let entry = try? Self.parse(header + key + tail, now: now),
                  newest == nil || entry.date > newest!.date else { continue }
            newest = entry
        }
        guard let newest, organization == (try Self.latestOrganization(historyURL, now: Date())) else {
            throw Failure.unavailable
        }
        return Observation(snapshot: newest.snapshot, scope: scope(for: organization))
    }

    /// Maximum number of cache entries opened per round; the read looks only for the response with the newest HTTP Date within the same organization,
    /// and when exceeded only the newest batch by modification time is kept, so trimmed old entries are never the target.
    static let maximumCandidates = 8192

    static func candidateFiles(in directory: URL) throws -> [URL] {
        let candidates = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ).filter { $0.lastPathComponent.range(of: #"^[0-9a-f]{16}_0$"#, options: .regularExpression) != nil }
        guard candidates.count > maximumCandidates else { return candidates }
        return candidates
            .map { url in
                (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(maximumCandidates)
            .map(\.0)
    }

    static func latestOrganization(_ url: URL, now: Date) throws -> String {
        struct History: Decodable {
            struct Sample: Decodable { let t: Double; let org: String }
            let version: Int
            let samples: [Sample]
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: 1_048_577), bytes.count <= 1_048_576,
              let history = try? JSONDecoder().decode(History.self, from: bytes), history.version == 2,
              let latest = history.samples.max(by: { $0.t < $1.t }), latest.t.isFinite,
              latest.t > 0, latest.t / 1000 <= now.timeIntervalSince1970 + 30,
              UUID(uuidString: latest.org) != nil else { throw Failure.unavailable }
        return latest.org.lowercased()
    }

    struct Entry { let date: Date; let snapshot: AgentQuotaSnapshot }

    static func parse(_ data: Data, now: Date) throws -> Entry {
        // Chromium simple_entry_format.h: header + key + stream1 + EOF1 + stream0 + SHA + EOF0.
        guard data.count >= 72, data.count <= 133_144,
              integer(data, at: 0, bytes: 8) == 0xfcfb6d1ba7725c30,
              integer(data, at: 8, bytes: 4) == 5,
              let keyLength = integer(data, at: 12, bytes: 4), keyLength <= 2048,
              24 + Int(keyLength) <= data.count,
              organization(from: data.subdata(in: 24..<24 + Int(keyLength))) != nil else {
            throw Failure.invalidData
        }
        let eof0 = data.count - 24
        guard integer(data, at: eof0, bytes: 8) == 0xf4fa6f45970d41d8,
              let flags = integer(data, at: eof0 + 8, bytes: 4), flags & ~3 == 0,
              let headerLength = integer(data, at: eof0 + 16, bytes: 4), headerLength <= 65_536 else {
            throw Failure.invalidData
        }
        let shaLength = flags & 2 == 0 ? 0 : 32
        let headerStart = eof0 - shaLength - Int(headerLength)
        let eof1 = headerStart - 24
        let bodyStart = 24 + Int(keyLength)
        guard eof1 >= bodyStart,
              integer(data, at: eof1, bytes: 8) == 0xf4fa6f45970d41d8 else { throw Failure.invalidData }
        if shaLength != 0 {
            let key = data.subdata(in: 24..<bodyStart)
            guard Data(SHA256.hash(data: key)) == data.subdata(in: eof0 - 32..<eof0) else {
                throw Failure.invalidData
            }
        }
        let body = data.subdata(in: bodyStart..<eof1)
        let headers = data.subdata(in: headerStart..<headerStart + Int(headerLength))
        try verifyCRC(body, data: data, eof: eof1)
        try verifyCRC(headers, data: data, eof: eof0)
        let fields = String(decoding: headers, as: UTF8.self).split(separator: "\0").map(String.init)
        guard headers.range(of: Data("HTTP/1.1 200\0".utf8)) != nil
                || headers.range(of: Data("HTTP/1.1 200 OK\0".utf8)) != nil
                || headers.range(of: Data("HTTP/2 200\0".utf8)) != nil,
              let dateText = field("date", in: fields),
              let date = httpDate(dateText), date <= now.addingTimeInterval(30) else { throw Failure.invalidData }
        let encoding = field("content-encoding", in: fields)?.lowercased()
        let decoded: Data
        switch encoding {
        case "zstd":
            var output = Data(count: 65_536)
            let count = output.withUnsafeMutableBytes { target in
                body.withUnsafeBytes { source in
                    ZSTD_decompress(target.baseAddress, target.count, source.baseAddress, source.count)
                }
            }
            guard ZSTD_isError(count) == 0, count <= output.count else { throw Failure.invalidData }
            output.count = count
            decoded = output
        case nil, "identity": decoded = body
        default: throw Failure.invalidData
        }
        let snapshot = try ClaudeUsageResponseParser.parse(decoded, now: now)
        return Entry(date: date, snapshot: snapshot)
    }

    private static func organization(from key: Data) -> String? {
        guard let text = String(data: key, encoding: .utf8),
              let start = text.range(of: "https://claude.ai/api/organizations/"),
              let url = URL(string: String(text[start.lowerBound...])), url.host == "claude.ai",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 4, parts[0] == "api", parts[1] == "organizations", parts[3] == "usage",
              UUID(uuidString: String(parts[2])) != nil else { return nil }
        return parts[2].lowercased()
    }

    static func integer(_ bytes: Data, at offset: Int, bytes count: Int) -> UInt64? {
        guard offset >= 0, count > 0, count <= 8, offset <= bytes.count - count else { return nil }
        return (0..<count).reduce(UInt64(0)) { $0 | UInt64(bytes[offset + $1]) << (8 * $1) }
    }

    private static func verifyCRC(_ bytes: Data, data: Data, eof: Int) throws {
        guard let flags = integer(data, at: eof + 8, bytes: 4), flags & ~3 == 0 else {
            throw Failure.invalidData
        }
        guard flags & 1 != 0 else { return }
        let checksum = bytes.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(bytes.count)) }
        guard let stored = integer(data, at: eof + 12, bytes: 4), stored == UInt64(checksum) else {
            throw Failure.invalidData
        }
    }

    private static func field(_ name: String, in fields: [String]) -> String? {
        fields.first(where: { $0.lowercased().hasPrefix(name + ":") })?
            .dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}
