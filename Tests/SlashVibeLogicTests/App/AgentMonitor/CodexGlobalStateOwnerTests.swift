import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Codex global state source (design/read-layer.md section "A6 Unified Read Layer"): unread-list diff -> view event.
/// The first read builds the baseline silently, the disappearing edge produces an event, the appearing edge is silent, a parse failure keeps the baseline, a vanished file clears the baseline,
/// gate disabled keeps the baseline, termination ends the stream; driven by real files via FSEvents.
@Suite struct CodexGlobalStateOwnerTests {

    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-codexgs-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var fileURL: URL {
        root.appendingPathComponent(".codex-global-state.json", isDirectory: false)
    }

    /// Write the global state file: the unread array sits under the two-level `identity → host` hash.
    @discardableResult
    private func writeState(unread: [String]) throws -> URL {
        let state: [String: Any] = [
            "desktop-first-seen-at-ms": 1_783_584_865_971,
            "electron-thread-read-state-v1": [
                "version": 1,
                "unreadByIdentity": [
                    "identity-hash-a": ["local:host-hash": unread],
                    "identity-hash-b": ["local:host-hash": []],
                ],
                "legacyMigration": ["unreadThreadIdsByHostId": ["local": []]],
            ] as [String: Any],
        ]
        let data = try JSONSerialization.data(withJSONObject: state)
        try data.write(to: fileURL)
        return fileURL
    }

    @Test func firstReadBuildsBaselineSilentlyThenRemovalEmitsViewed() async throws {
        // The first read only builds the baseline (historical unread is not "just viewed"); only a disappearing edge after the baseline is built is an event.
        try writeState(unread: ["thread-a", "thread-b"])
        let source = CodexGlobalStateOwner(fileURL: fileURL, watcherLatency: 60)
        let recorder = ViewedRecorder()
        let pump = await recorder.startPump(source: source)
        defer { pump.cancel(); Task { await source.shutdown() } }

        await source.activate()
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await recorder.events.isEmpty, "first read builds the baseline and produces no event")

        try writeState(unread: ["thread-b"])
        await source.reconcile()
        #expect(
            await recorder.waitFor { $0.map(\.sessionID.productSessionID) == ["thread-a"] },
            "thread-a disappearing from the unread list = view event"
        )
        #expect(
            await recorder.events.allSatisfy { $0.sessionID.product == .codex },
            "identity aligns with the Codex session (thread id is the rollout uuid)"
        )
    }

    @Test func fseventsDrivesDiffWithoutManualReconcile() async throws {
        // FSEvents is the primary driver: file write events trigger the diff, independent of TTL ticks.
        try writeState(unread: ["thread-fs"])
        let source = CodexGlobalStateOwner(fileURL: fileURL)
        let recorder = ViewedRecorder()
        let pump = await recorder.startPump(source: source)
        defer { pump.cancel(); Task { await source.shutdown() } }

        await source.activate()
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(200))

        try writeState(unread: [])
        #expect(
            await recorder.waitFor { $0.map(\.sessionID.productSessionID) == ["thread-fs"] },
            "FSEvents write event drives the disappearing edge"
        )
    }

    @Test func malformedContentKeepsBaseline() async throws {
        // An unrecognizable structure skips this round and leaves the baseline untouched; the diff of later valid writes still holds.
        try writeState(unread: ["thread-a", "thread-b"])
        let source = CodexGlobalStateOwner(fileURL: fileURL, watcherLatency: 60)
        let recorder = ViewedRecorder()
        let pump = await recorder.startPump(source: source)
        defer { pump.cancel(); Task { await source.shutdown() } }

        await source.activate()
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(200))

        try Data("not-json{".utf8).write(to: fileURL)
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await recorder.events.isEmpty, "garbage content produces no event and does not wrongly clear the baseline")

        try writeState(unread: ["thread-b"])
        await source.reconcile()
        #expect(
            await recorder.waitFor { $0.map(\.sessionID.productSessionID) == ["thread-a"] },
            "baseline survives the garbage round, diff continues to hold"
        )
    }

    @Test func missingFileClearsBaselineAndRebuildsOnReturn() async throws {
        // A vanished file (Codex reset / uninstall) clears the baseline; a rewritten file is rebuilt as a first read, with no replay.
        try writeState(unread: ["thread-a"])
        let source = CodexGlobalStateOwner(fileURL: fileURL, watcherLatency: 60)
        let recorder = ViewedRecorder()
        let pump = await recorder.startPump(source: source)
        defer { pump.cancel(); Task { await source.shutdown() } }

        await source.activate()
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(200))

        try FileManager.default.removeItem(at: fileURL)
        await source.reconcile()
        try writeState(unread: ["thread-a", "thread-b"])
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await recorder.events.isEmpty, "rebuilt baseline is silent")

        try writeState(unread: [])
        await source.reconcile()
        #expect(
            await recorder.waitFor {
                $0.map(\.sessionID.productSessionID) == ["thread-a", "thread-b"]
            },
            "diffs after the rebuild are produced as usual (delivered in order)"
        )
    }

    @Test func deactivateKeepsBaselineAndLateDiffStillEmits() async throws {
        // Gate disabled keeps the baseline; views during the disabled period are replayed as late edges by the first reconciliation after resume.
        try writeState(unread: ["thread-late"])
        let source = CodexGlobalStateOwner(fileURL: fileURL, watcherLatency: 60)
        let recorder = ViewedRecorder()
        let pump = await recorder.startPump(source: source)
        defer { pump.cancel(); Task { await source.shutdown() } }

        await source.activate()
        await source.reconcile()
        try await Task.sleep(for: .milliseconds(200))

        await source.deactivate()
        try writeState(unread: [])
        try await Task.sleep(for: .milliseconds(100))
        #expect(await recorder.events.isEmpty, "no reads are driven while disabled")

        await source.activate()
        await source.reconcile()
        #expect(
            await recorder.waitFor { $0.map(\.sessionID.productSessionID) == ["thread-late"] },
            "views from the disabled period are replayed after resume"
        )
    }

    @Test func shutdownFinishesViewedStream() async throws {
        try writeState(unread: ["thread-final"])
        let source = CodexGlobalStateOwner(fileURL: fileURL, watcherLatency: 60)
        let recorder = ViewedRecorder()
        let pump = await recorder.startPump(source: source)

        await source.activate()
        await source.shutdown()

        #expect(await recorder.waitForFinished(), "view stream should end after shutdown()")
        let count = await recorder.events.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(
            await recorder.events.count == count,
            "no events are injected after termination"
        )
        pump.cancel()
    }
}

/// Unread-list parsing (pure function): multi-level identity / host flattening, three-state return semantics.
@Suite struct CodexGlobalStateParserTests {

    private func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test func flattensUnreadAcrossIdentitiesAndHosts() throws {
        let data = try encode([
            "electron-thread-read-state-v1": [
                "unreadByIdentity": [
                    "identity-a": [
                        "local:host-1": ["thread-1", "thread-2"],
                        "local:host-2": ["thread-2", "thread-3"],
                    ],
                    "identity-b": [
                        "local:host-1": ["thread-4"],
                    ],
                ] as [String: Any],
            ]
        ])
        #expect(
            CodexGlobalStateParser.unreadThreadIDs(from: data)
                == ["thread-1", "thread-2", "thread-3", "thread-4"],
            "multi-level identity×host flattened to a union"
        )
    }

    @Test func malformedBranchesAreSkippedNotFatal() throws {
        // A malformed single identity / host shape only skips that branch; the rest is flattened as usual.
        let data = try encode([
            "electron-thread-read-state-v1": [
                "unreadByIdentity": [
                    "identity-a": ["local:host": ["thread-1"]],
                    "identity-b": ["local:host": "not-a-list"],
                    "identity-c": "not-a-map",
                ] as [String: Any],
            ]
        ])
        #expect(CodexGlobalStateParser.unreadThreadIDs(from: data) == ["thread-1"])
    }
}

/// Records pumped-in view events and marks stream end.
private actor ViewedRecorder {
    private(set) var events: [SessionViewedEvent] = []
    private(set) var isFinished = false

    func record(_ event: SessionViewedEvent) { events.append(event) }
    func markFinished() { isFinished = true }

    func startPump(source: CodexGlobalStateOwner) -> Task<Void, Never> {
        Task {
            for await event in source.viewed {
                await self.record(event)
            }
            await self.markFinished()
        }
    }

    func waitFor(
        timeout: TimeInterval = 5,
        _ condition: @Sendable ([SessionViewedEvent]) -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(events) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(events)
    }

    func waitForFinished(timeout: TimeInterval = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isFinished { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return isFinished
    }
}
