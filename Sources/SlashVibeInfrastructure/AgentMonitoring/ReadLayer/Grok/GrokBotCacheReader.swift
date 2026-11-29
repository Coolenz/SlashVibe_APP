import Foundation

/// The Grok Bot local cache format does not match. A missing directory is not an error (see `GrokBotCacheReader.read()`).
public enum GrokBotCacheError: Error, Equatable, Sendable {
    case formatMismatch(String)
}

public struct GrokBotRosterRow: Equatable, Sendable {
    public let id: String
    public let name: String
    public let lastActivityAt: Date?
    public let hasUnread: Bool
    /// Hidden or removed in the sidebar: the user cannot see it in Grok Bot, so it is not shown as a session.
    public let isOffSidebar: Bool
}

public struct GrokBotCacheSnapshot: Equatable, Sendable {
    public let roster: [GrokBotRosterRow]
    /// botId → transcript blob. Only bots that have been opened in Grok Bot have one.
    public let transcripts: [String: URL]
}

/// Reads `~/Library/Application Support/Grok Bot/sand-client-persistence/`.
///
/// Format based on Grok Bot 1.2.3 measurements (non-public interface): the file name is the lowercase unpadded base32 of the key plus `.blob`;
/// content `{ "schemaVersion": N, "value": … }`. The roster is schemaVersion 4 and the transcript is 1;
/// when the version number or a required field does not match, it throws `formatMismatch` rather than returning an empty list that pretends to be normal.
public struct GrokBotCacheReader: Sendable {
    static let rosterSchemaVersion = 4
    static let transcriptSchemaVersion = 1
    static let rosterKeySuffix = ".roster.last-roster"
    static let transcriptKeyMarker = ".transcript.replicas."

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func defaultRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence", isDirectory: true)
    }

    /// `nil` = the cache directory does not exist (not installed or Grok Bot never used), and the caller does not enable this source.
    public func read() throws(GrokBotCacheError) -> GrokBotCacheSnapshot? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        } catch {
            throw .formatMismatch("cache directory unreadable: \(error.localizedDescription)")
        }
        var rosterFile: URL?
        var transcripts: [String: URL] = [:]
        for name in names where name.hasSuffix(".blob") {
            guard let key = Self.decodeKey(fileName: name) else { continue }
            let url = root.appendingPathComponent(name)
            if key.hasSuffix(Self.rosterKeySuffix) {
                rosterFile = url
            } else if let range = key.range(of: Self.transcriptKeyMarker) {
                let botID = String(key[range.upperBound...])
                if !botID.isEmpty { transcripts[botID] = url }
            }
        }
        guard let rosterFile else { throw .formatMismatch("roster.last-roster missing") }
        let value = try Self.loadValue(rosterFile, schemaVersion: Self.rosterSchemaVersion, what: "roster")
        guard let rows = value["rows"] as? [[String: Any]] else { throw .formatMismatch("roster rows missing") }
        let roster = try rows.map { row throws(GrokBotCacheError) -> GrokBotRosterRow in
            guard let id = row["id"] as? String, !id.isEmpty, let name = row["name"] as? String else {
                throw .formatMismatch("roster row without id/name")
            }
            let activity = Self.milliseconds(row["lastActivityAt"]) ?? Self.milliseconds(row["updatedAt"])
            return GrokBotRosterRow(
                id: id,
                name: name,
                lastActivityAt: activity,
                hasUnread: row["hasUnread"] as? Bool ?? false,
                isOffSidebar: (row["isRemovedFromSidebar"] as? Bool ?? false) || (row["isHiddenFromSidebar"] as? Bool ?? false)
            )
        }
        return GrokBotCacheSnapshot(roster: roster, transcripts: transcripts)
    }

    public func entries(at url: URL) throws(GrokBotCacheError) -> [GrokBotEntry] {
        let value = try Self.loadValue(url, schemaVersion: Self.transcriptSchemaVersion, what: "transcript")
        guard let entries = value["entries"] as? [[String: Any]] else {
            throw .formatMismatch("transcript entries missing")
        }
        return try entries.map { entry throws(GrokBotCacheError) in try GrokBotEntry.decode(entry) }
    }

    // MARK: - Parsing primitives

    static func loadValue(_ url: URL, schemaVersion: Int, what: String) throws(GrokBotCacheError) -> [String: Any] {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        } catch {
            throw .formatMismatch("\(what) unreadable: \(error.localizedDescription)")
        }
        guard let top = object as? [String: Any], let version = top["schemaVersion"] as? Int else {
            throw .formatMismatch("\(what) has no schemaVersion")
        }
        guard version == schemaVersion else {
            throw .formatMismatch("\(what) schemaVersion \(version), expected \(schemaVersion)")
        }
        guard let value = top["value"] as? [String: Any] else { throw .formatMismatch("\(what) has no value") }
        return value
    }

    static func milliseconds(_ raw: Any?) -> Date? {
        guard let number = integerNumber(raw) else { return nil }
        return Date(timeIntervalSince1970: number.doubleValue / 1000)
    }

    /// JSON number; excludes true/false (after bridging, `is Bool` also treats 0 and 1 as booleans, so they can only be told apart by CF type).
    static func integerNumber(_ raw: Any?) -> NSNumber? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static let base32Alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    /// RFC 4648 base32 (case-insensitive, unpadded). An illegal character or non-UTF-8 → nil, and the caller skips that file.
    static func decodeKey(fileName: String) -> String? {
        guard fileName.hasSuffix(".blob") else { return nil }
        var bits = 0, buffer = 0
        var bytes: [UInt8] = []
        for scalar in fileName.dropLast(5).uppercased().utf8 {
            guard let index = base32Alphabet.firstIndex(of: scalar) else { return nil }
            buffer = (buffer << 5) | index
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}
