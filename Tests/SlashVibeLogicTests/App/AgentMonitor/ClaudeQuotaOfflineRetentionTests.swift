import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure
import Testing

@Suite(.timeLimit(.minutes(1))) struct ClaudeQuotaOfflineRetentionTests {
    @Test func failedReadRetainsUnexpiredDesktopQuotaAndPersistsIt() async throws {
        let fixture = DesktopQuotaFixture()
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        let source = makeSource(fixture, cache: cache)
        await source.activate()
        await source.refreshDesktopUsage()
        fixture.change(to: .unavailable)
        await source.refreshDesktopUsage()
        await source.shutdown()
        var iterator = source.snapshots.makeAsyncIterator()
        let retained = try #require(await iterator.next())
        #expect(retained.primary == fixture.snapshot.primary)
        #expect(retained.secondary == fixture.snapshot.secondary)
        #expect(try cache.load(now: Date(), desktopScope: fixture.scope())?.primary?.usedPercent == 23)
    }

    @Test func offlineWindowsExpireIndependentlyAndNeverBecomeZero() async throws {
        let fixture = DesktopQuotaFixture()
        let source = makeSource(fixture)
        await source.activate()
        await source.refreshDesktopUsage()
        fixture.change(to: .unavailable)
        await source.refreshDesktopUsage()
        await source.expireWindows(at: fixture.snapshot.observedAt.addingTimeInterval(7200))
        var iterator = source.snapshots.makeAsyncIterator()
        let primaryExpired = try #require(await iterator.next())
        #expect(primaryExpired.primary == nil)
        #expect(primaryExpired.secondary?.usedPercent == 41)
        await source.expireWindows(at: fixture.snapshot.observedAt.addingTimeInterval(172800))
        await source.shutdown()
        let bothExpired = try #require(await iterator.next())
        #expect(bothExpired.primary == nil)
        #expect(bothExpired.secondary == nil)
    }

    @Test func confirmedScopeChangeClearsOldDisplayEvenWhenNewCacheIsUnavailable() async throws {
        let fixture = DesktopQuotaFixture()
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        let source = makeSource(fixture, cache: cache)
        await source.activate()
        await source.refreshDesktopUsage()
        fixture.change(to: .unavailable, scope: "other")
        await source.refreshDesktopUsage()
        await source.shutdown()
        var iterator = source.snapshots.makeAsyncIterator()
        #expect(await iterator.next()?.primary == nil)
        #expect(try cache.load(now: Date(), desktopScope: fixture.scope()) == nil)
    }

    @Test func explicitEmptyResponseReplacesRetainedNumbersOnDiskAndInMemory() async throws {
        let fixture = DesktopQuotaFixture()
        let location = temporaryLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let cache = ClaudeQuotaCache(fileURL: location)
        let source = makeSource(fixture, cache: cache)
        await source.activate()
        await source.refreshDesktopUsage()
        fixture.change(to: .empty)
        await source.refreshDesktopUsage()
        fixture.change(to: .unavailable)
        await source.refreshDesktopUsage()
        await source.shutdown()
        var iterator = source.snapshots.makeAsyncIterator()
        #expect(await iterator.next()?.primary == nil)
        #expect(try cache.load(now: Date(), desktopScope: fixture.scope())?.primary == nil)
    }

    @Test func initiallyUnavailableDoesNotFabricateQuota() async {
        let fixture = DesktopQuotaFixture()
        fixture.change(to: .unavailable)
        let source = makeSource(fixture)
        await source.activate()
        await source.refreshDesktopUsage()
        await source.shutdown()
        var iterator = source.snapshots.makeAsyncIterator()
        #expect(await iterator.next()?.primary == nil)
    }

    private func makeSource(_ fixture: DesktopQuotaFixture, cache: ClaudeQuotaCache? = nil) -> ClaudeStatusLineQuotaSource {
        ClaudeStatusLineQuotaSource(
            transport: HookTransport(sockets: [:]), cache: cache,
            desktopUsage: ClaudeDesktopUsageCacheReader(
                read: { try fixture.read() }, scope: { fixture.scope() }
            )
        )
    }

    private func temporaryLocation() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("quota.json")
    }
}

private final class DesktopQuotaFixture: @unchecked Sendable {
    enum Behavior { case valid, unavailable, empty }
    let snapshot: AgentQuotaSnapshot
    private let lock = NSLock()
    private var behavior: Behavior = .valid
    private var currentScope = "scope-a"

    init() {
        let now = Date()
        snapshot = .init(
            agentId: "claude-code", observedAt: now,
            primary: .init(usedPercent: 23, windowMinutes: 300, resetsAt: now.addingTimeInterval(3600)),
            secondary: .init(usedPercent: 41, windowMinutes: 10080, resetsAt: now.addingTimeInterval(86400))
        )
    }

    func change(to behavior: Behavior, scope: String? = nil) {
        lock.withLock {
            self.behavior = behavior
            if let scope { currentScope = scope }
        }
    }

    func scope() -> String { lock.withLock { currentScope } }

    func read() throws -> AgentQuotaSnapshot {
        try lock.withLock {
            switch behavior {
            case .valid: return snapshot
            case .empty: return .init(agentId: "claude-code", observedAt: Date())
            case .unavailable: throw ClaudeDesktopUsageCacheReader.Failure.unavailable
            }
        }
    }
}
