import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public struct ClaudeQuotaCache: Sendable {
    private let fileURL: URL
    private static let maximumBytes = 16_384

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func load(now: Date, desktopScope: String? = nil) throws -> AgentQuotaSnapshot? {
        try restore(now: now, desktopScope: desktopScope)?.snapshot
    }

    func restore(
        now: Date, desktopScope: String?
    ) throws -> (snapshot: AgentQuotaSnapshot, desktopScope: String?)? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let file = try FileHandle(forReadingFrom: fileURL)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: Self.maximumBytes + 1),
              data.count <= Self.maximumBytes else { throw CacheError.invalidData }
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        let supportedVersion = (entry.version == 1 && entry.desktopScope == nil)
            || (entry.version == 2 && entry.desktopScope != nil)
        guard supportedVersion, entry.recordedAt <= now.addingTimeInterval(30) else {
            throw CacheError.invalidData
        }
        guard entry.desktopScope == nil || entry.desktopScope == desktopScope else { return nil }
        let snapshot = AgentQuotaSnapshot(
            agentId: ClaudeStatusLineQuotaParser.agentID,
            observedAt: now,
            primary: entry.primary?.window(now: now, minutes: 300),
            secondary: entry.secondary?.window(now: now, minutes: 10_080)
        )
        return (snapshot, entry.desktopScope)
    }

    func save(_ snapshot: AgentQuotaSnapshot, desktopScope: String? = nil) throws {
        let entry = Entry(
            version: desktopScope == nil ? 1 : 2, recordedAt: snapshot.observedAt,
            primary: snapshot.primary.flatMap(Window.init),
            secondary: snapshot.secondary.flatMap(Window.init),
            desktopScope: desktopScope
        )
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try JSONEncoder().encode(entry).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    enum CacheError: Error { case invalidData }

    private struct Entry: Codable {
        let version: Int
        let recordedAt: Date
        let primary: Window?
        let secondary: Window?
        let desktopScope: String?
    }

    private struct Window: Codable {
        let usedPercent: Double
        let resetsAt: Date

        init?(_ window: AgentQuotaWindow) {
            guard let reset = window.resetsAt else { return nil }
            usedPercent = window.usedPercent
            resetsAt = reset
        }

        func window(now: Date, minutes: Int) -> AgentQuotaWindow? {
            guard usedPercent.isFinite, (0...100).contains(usedPercent), resetsAt > now else { return nil }
            return AgentQuotaWindow(usedPercent: usedPercent, windowMinutes: minutes, resetsAt: resetsAt)
        }
    }
}
