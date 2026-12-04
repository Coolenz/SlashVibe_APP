import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Token-derivation consumer (runtime observation scope): tail subscription counts only new lines, Codex
/// cumulative diff, archive stops counting, re-subscription does not double count. The tail pool uses the real implementation + temp files driving
/// ticks directly; the manifest source and store use local doubles.
@Suite struct SessionTokenUsageTrackerTests {

    // MARK: - Doubles

    /// Manifest source double: keeps history and replays it on new subscriptions (aligned with the real owner's
    /// "cold-start batch goes into the buffer without loss" semantics — a deliver before subscribing is not lost).
    private final class ManifestSourceDouble: SessionManifestSource, @unchecked Sendable {
        private let lock = NSLock()
        private var history: [SessionManifestEntry] = []
        private var continuations: [AsyncStream<SessionManifestEntry>.Continuation] = []

        func makeEntriesStream() async -> AsyncStream<SessionManifestEntry> {
            makeEntriesStreamLocked()
        }

        /// Extract the lock section into a synchronous method: NSLock is unavailable in an async context.
        private func makeEntriesStreamLocked() -> AsyncStream<SessionManifestEntry> {
            lock.lock()
            defer { lock.unlock() }
            let (stream, continuation) = AsyncStream.makeStream(of: SessionManifestEntry.self)
            for entry in history {
                continuation.yield(entry)
            }
            continuations.append(continuation)
            return stream
        }

        func deliver(_ entry: SessionManifestEntry) {
            lock.lock()
            history.append(entry)
            let targets = continuations
            lock.unlock()
            for continuation in targets {
                continuation.yield(entry)
            }
        }
    }

    actor StoreSpy: UsageStatsStore {
        struct Add: Equatable {
            var provider: String
            var inputTokens: Int
            var outputTokens: Int
            var totalTokens: Int
            var promptCount: Int
        }

        private(set) var adds: [Add] = []

        func recordVoiceSession(at date: Date, duration: TimeInterval, wordCount: Int) {}

        func addTokenUsage(
            provider: String,
            at date: Date,
            inputTokens: Int,
            outputTokens: Int,
            totalTokens: Int,
            promptCount: Int
        ) {
            adds.append(Add(
                provider: provider,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                totalTokens: totalTokens,
                promptCount: promptCount
            ))
        }

        func monthlyStats(at date: Date) throws -> MonthlyUsageStats {
            MonthlyUsageStats()
        }
    }

    // MARK: - Fixtures

    private let timestampISO = "2026-02-25T06:13:20.000Z"

    private func makeWorld() throws -> (root: URL, claudeManifest: ManifestSourceDouble, codexManifest: ManifestSourceDouble, claudePool: FileTailPool, codexPool: FileTailPool, store: StoreSpy, tracker: SessionTokenUsageTracker) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-token-tracker-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let claudeManifest = ManifestSourceDouble()
        let codexManifest = ManifestSourceDouble()
        let claudePool = FileTailPool()
        let codexPool = FileTailPool()
        let store = StoreSpy()
        let claudeProvider = UsageProvider(
            id: "claude",
            manifests: [claudeManifest],
            tailPool: claudePool,
            lineSignal: { line in
                ClaudeTranscriptTokenReader.signal(fromLine: line).map { signal in
                    UsageSignal(
                        usage: signal.assistantUsage.map {
                            UsageSignal.Usage.increment(
                                inputTokens: $0.inputTokens,
                                outputTokens: $0.outputTokens,
                                totalTokens: $0.totalTokens
                            )
                        },
                        isHumanPrompt: signal.isHumanPrompt
                    )
                }
            }
        )
        let codexProvider = UsageProvider(
            id: "codex",
            manifests: [codexManifest],
            tailPool: codexPool,
            lineSignal: { line in
                CodexRolloutTokenReader.signal(fromLine: line).map { signal in
                    UsageSignal(
                        usage: signal.cumulativeUsage.map {
                            UsageSignal.Usage.cumulative(
                                inputTokens: $0.inputTokens,
                                outputTokens: $0.outputTokens,
                                totalTokens: $0.totalTokens
                            )
                        },
                        isHumanPrompt: signal.isHumanPrompt
                    )
                }
            }
        )
        let tracker = SessionTokenUsageTracker(
            providers: [claudeProvider, codexProvider],
            store: store,
            clock: { Date(timeIntervalSince1970: 1_772_000_000) }
        )
        return (root, claudeManifest, codexManifest, claudePool, codexPool, store, tracker)
    }

    private func writeFile(_ url: URL, lines: [String]) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private func appendLine(_ url: URL, line: String) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
    }

    private func claudeAssistantLine(input: Int, output: Int) -> String {
        """
        {"type":"assistant","timestamp":"\(timestampISO)","message":{"usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
        """
    }

    private func claudePromptLine(_ id: String) -> String {
        """
        {"type":"user","promptId":"\(id)","timestamp":"\(timestampISO)","message":{"content":"hello"},"origin":{"kind":"human"}}
        """
    }

    private func codexTokenCountLine(total: Int) -> String {
        """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(total - 100),"output_tokens":100,"total_tokens":\(total)}}}}
        """
    }

    private func codexUserMessageLine() -> String {
        """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"user_message","message":"hello"}}
        """
    }

    private func claudeEntry(sessionID: String, recordPath: URL, lastActivityAt: Date? = nil) -> SessionManifestEntry {
        SessionManifestEntry(
            sessionID: SessionID(product: .claudeCode, productSessionID: sessionID),
            lastActivityAt: lastActivityAt,
            recordPath: recordPath
        )
    }

    private func codexEntry(sessionID: String, recordPath: URL) -> SessionManifestEntry {
        SessionManifestEntry(
            sessionID: SessionID(product: .codex, productSessionID: sessionID),
            lastActivityAt: Date(timeIntervalSince1970: 1_772_000_000),
            recordPath: recordPath
        )
    }

    /// An end-join subscription starts from the file length at stat time — appended lines must wait for the subscription to be established first,
    /// otherwise the new lines would be skipped as existing content. The tracking table inside the polling pool serves as a barrier.
    private func waitUntilTracked(
        _ pool: FileTailPool,
        path: URL,
        timeout: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pool.trackedPaths.contains(path) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Subscription release lands on the pool side asynchronously via task cancel → onTermination → removeSubscriber:
    /// poll and wait for the removal before asserting "no more reads".
    private func waitUntilUntracked(
        _ pool: FileTailPool,
        path: URL,
        timeout: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !pool.trackedPaths.contains(path) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Subscription establishment and manifest consumption are both async: poll while ticking until the add count is reached or time out.
    private func driveUntilAdds(
        pool: FileTailPool,
        store: StoreSpy,
        count: Int,
        timeout: TimeInterval = 3
    ) async -> [StoreSpy.Add] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            pool.tick()
            let adds = await store.adds
            if adds.count >= count { return adds }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await store.adds
    }

    /// Drive several beats and confirm no add is produced anymore (for negative assertions).
    private func driveQuiescent(pool: FileTailPool, store: StoreSpy, ticks: Int = 10) async -> [StoreSpy.Add] {
        for _ in 0..<ticks {
            pool.tick()
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await store.adds
    }

    // MARK: - Tests

    @Test
    func claudeCountsOnlyPostSubscriptionLines() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let transcript = world.root.appendingPathComponent("claude-1.jsonl")
        // 500 usage already present before tailing: the tail subscription does not replay, not counted.
        try writeFile(transcript, lines: [claudeAssistantLine(input: 450, output: 50)])

        await world.tracker.activate()
        world.claudeManifest.deliver(claudeEntry(sessionID: "claude-1", recordPath: transcript))
        _ = await driveQuiescent(pool: world.claudePool, store: world.store, ticks: 5)
        var adds = await world.store.adds
        #expect(adds.isEmpty)

        // Only lines added after the subscription count: assistant 110 + prompt 1.
        try appendLine(transcript, line: claudePromptLine("t1"))
        try appendLine(transcript, line: claudeAssistantLine(input: 100, output: 10))
        adds = await driveUntilAdds(pool: world.claudePool, store: world.store, count: 1)
        #expect(adds == [StoreSpy.Add(
            provider: "claude",
            inputTokens: 100,
            outputTokens: 10,
            totalTokens: 110,
            promptCount: 1
        )])
    }

    @Test
    func codexDiffsCumulativeValuesWithFirstSeenAsBaseline() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let rollout = world.root.appendingPathComponent("rollout-1.jsonl")
        try writeFile(rollout, lines: [
            "{\"timestamp\":\"\(timestampISO)\",\"type\":\"session_meta\",\"payload\":{\"id\":\"codex-1\"}}",
            codexTokenCountLine(total: 1_000),
        ])

        await world.tracker.activate()
        world.codexManifest.deliver(codexEntry(sessionID: "codex-1", recordPath: rollout))
        await waitUntilTracked(world.codexPool, path: rollout)

        // The first cumulative event after the subscription = baseline, counts a 0 delta (no store write).
        try appendLine(rollout, line: codexTokenCountLine(total: 1_600))
        _ = await driveQuiescent(pool: world.codexPool, store: world.store, ticks: 5)
        var adds = await world.store.adds
        #expect(adds.isEmpty)

        // Subsequent events are diffed: input 1900-1500=400, output 100-100=0 (each field diffed separately),
        // total 400, prompt 1.
        try appendLine(rollout, line: codexUserMessageLine())
        try appendLine(rollout, line: codexTokenCountLine(total: 2_000))
        adds = await driveUntilAdds(pool: world.codexPool, store: world.store, count: 1)
        #expect(adds == [StoreSpy.Add(
            provider: "codex",
            inputTokens: 400,
            outputTokens: 0,
            totalTokens: 400,
            promptCount: 1
        )])
    }

    @Test
    func archivedEntryStopsCounting() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let transcript = world.root.appendingPathComponent("claude-2.jsonl")
        try writeFile(transcript, lines: [claudeAssistantLine(input: 450, output: 50)])

        await world.tracker.activate()
        var entry = claudeEntry(sessionID: "claude-2", recordPath: transcript)
        world.claudeManifest.deliver(entry)
        await waitUntilTracked(world.claudePool, path: transcript)
        try appendLine(transcript, line: claudeAssistantLine(input: 100, output: 10))
        _ = await driveUntilAdds(pool: world.claudePool, store: world.store, count: 1)

        // Archive = the only removal signal: stopping the subscription stops counting.
        entry.isArchived = true
        world.claudeManifest.deliver(entry)
        try appendLine(transcript, line: claudeAssistantLine(input: 999, output: 1))
        let adds = await driveQuiescent(pool: world.claudePool, store: world.store)
        #expect(adds.count == 1)
    }

    @Test
    func recordPathChangeResubscribesAtEndOfNewFile() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let oldPath = world.root.appendingPathComponent("claude-3.jsonl")
        let newPath = world.root.appendingPathComponent("claude-3_compact.jsonl")
        try writeFile(oldPath, lines: [claudeAssistantLine(input: 400, output: 50)])
        // The renamed file contains the full history (compaction semantics).
        try writeFile(newPath, lines: [
            claudeAssistantLine(input: 400, output: 50),
            claudeAssistantLine(input: 200, output: 50),
        ])

        await world.tracker.activate()
        world.claudeManifest.deliver(claudeEntry(sessionID: "claude-3", recordPath: oldPath))
        await waitUntilTracked(world.claudePool, path: oldPath)
        try appendLine(oldPath, line: claudePromptLine("t1"))
        _ = await driveUntilAdds(pool: world.claudePool, store: world.store, count: 1)

        // Re-subscribe on a changed path: the new file's existing content is not replayed (no double counting), only new appends count.
        world.claudeManifest.deliver(claudeEntry(sessionID: "claude-3", recordPath: newPath))
        await waitUntilTracked(world.claudePool, path: newPath)
        try appendLine(newPath, line: claudeAssistantLine(input: 30, output: 5))
        let adds = await driveUntilAdds(pool: world.claudePool, store: world.store, count: 2)
        #expect(adds.count == 2)
        #expect(adds.last == StoreSpy.Add(
            provider: "claude",
            inputTokens: 30,
            outputTokens: 5,
            totalTokens: 35,
            promptCount: 0
        ))
    }

    // MARK: - consent gating

    @Test
    func consentOffReleasesTailsAndStopsCounting() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let transcript = world.root.appendingPathComponent("claude-6.jsonl")
        try writeFile(transcript, lines: [claudeAssistantLine(input: 450, output: 50)])

        await world.tracker.activate()
        world.claudeManifest.deliver(claudeEntry(sessionID: "claude-6", recordPath: transcript))
        await waitUntilTracked(world.claudePool, path: transcript)
        try appendLine(transcript, line: claudeAssistantLine(input: 100, output: 10))
        _ = await driveUntilAdds(pool: world.claudePool, store: world.store, count: 1)

        // Consent turned off: tailing is released (stops reading when the pool subscription count drops to zero), later lines do not count.
        await world.tracker.applyConsent(["codex"])
        await waitUntilUntracked(world.claudePool, path: transcript)
        try appendLine(transcript, line: claudeAssistantLine(input: 999, output: 1))
        let adds = await driveQuiescent(pool: world.claudePool, store: world.store)
        #expect(adds.count == 1)
    }

    @Test
    func consentOffFiltersManifestAdmissions() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let transcript = world.root.appendingPathComponent("claude-7.jsonl")
        try writeFile(transcript, lines: [claudeAssistantLine(input: 450, output: 50)])

        await world.tracker.activate()
        await world.tracker.applyConsent([])
        world.claudeManifest.deliver(claudeEntry(sessionID: "claude-7", recordPath: transcript))
        try appendLine(transcript, line: claudeAssistantLine(input: 100, output: 10))
        let adds = await driveQuiescent(pool: world.claudePool, store: world.store)
        #expect(adds.isEmpty)
        #expect(!world.claudePool.trackedPaths.contains(transcript))
    }

    @Test
    func consentBackOnReAdmitsFromEndWithoutBackfill() async throws {
        let world = try makeWorld()
        defer { try? FileManager.default.removeItem(at: world.root) }
        let transcript = world.root.appendingPathComponent("claude-8.jsonl")
        try writeFile(transcript, lines: [claudeAssistantLine(input: 450, output: 50)])

        await world.tracker.activate()
        await world.tracker.applyConsent([])
        // Lines appended while it was off: after re-enabling, continue counting from the end, no backfill.
        try appendLine(transcript, line: claudeAssistantLine(input: 500, output: 50))

        await world.tracker.applyConsent(["claude"])
        world.claudeManifest.deliver(claudeEntry(sessionID: "claude-8", recordPath: transcript))
        await waitUntilTracked(world.claudePool, path: transcript)
        try appendLine(transcript, line: claudeAssistantLine(input: 30, output: 5))
        let adds = await driveUntilAdds(pool: world.claudePool, store: world.store, count: 1)
        #expect(adds == [StoreSpy.Add(
            provider: "claude",
            inputTokens: 30,
            outputTokens: 5,
            totalTokens: 35,
            promptCount: 0
        )])
    }

}
