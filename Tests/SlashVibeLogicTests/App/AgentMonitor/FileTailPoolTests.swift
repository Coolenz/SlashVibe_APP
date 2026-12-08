import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Tail pool (`FileTailSource` implementation, design/read-layer.md "Unified read layer"): start offset, incremental fan-out,
/// truncation reset, file-disappearance termination.
@Suite struct FileTailPoolTests {

    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-tailpool-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    private func writeFile(name: String, lines: [String]) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    private func appendLine(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
    }

    @Test
    func incrementsDeliverFromStartingOffset() async throws {
        let url = try writeFile(
            name: "a.jsonl",
            lines: ["{\"n\":1}", "{\"n\":2}", "{\"n\":3}"])
        let pool = FileTailPool()

        // Subscribe from the byte offset of line 3: receive only line 3. A plain string (real newline counting).
        let prefix = Data("{\"n\":1}\n{\"n\":2}\n".utf8)
        let stream = pool.increments(for: url, startingAt: UInt64(prefix.count))
        let probe = TailProbe(stream: stream)
        await probe.start()
        pool.tick()

        let increments = await probe.collect(max: 1, timeout: 2)
        #expect(increments.map(\.lines) == [["{\"n\":3}"]])
    }

    @Test
    func appendedLinesArriveOnLaterTicks() async throws {
        let url = try writeFile(name: "b.jsonl", lines: ["{\"n\":1}"])
        let pool = FileTailPool()
        let stream = pool.increments(for: url, startingAt: 0)
        let probe = TailProbe(stream: stream)
        await probe.start()

        pool.tick()
        var increments = await probe.collect(max: 1, timeout: 2)
        #expect(increments.map(\.lines) == [["{\"n\":1}"]])

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"n\":2}\n".utf8))
        try handle.close()
        pool.tick()
        increments += await probe.collect(max: 1, timeout: 2)
        #expect(increments.count == 2)

        // A round with no new data: nothing delivered.
        pool.tick()
        let quiet = await probe.collect(max: 1, timeout: 1)
        #expect(quiet.isEmpty)
    }

    @Test
    func vanishingFileTerminatesSubscription() async throws {
        let url = try writeFile(name: "c.jsonl", lines: ["{\"n\":1}"])
        let pool = FileTailPool()
        let stream = pool.increments(for: url, startingAt: 0)
        let probe = TailProbe(stream: stream)
        await probe.start()
        pool.tick()
        _ = await probe.collect(max: 1, timeout: 2)

        try FileManager.default.removeItem(at: url)
        pool.tick()

        #expect(await probe.waitForFinish(timeout: 2))
        #expect(pool.trackedPaths.isEmpty)   // tracking released together
    }

    @Test
    func unreadableFileKeepsItsSubscriptionAndDeliversWhatWasWrittenMeanwhile() async throws {
        // A file that is there and cannot be opened is not a vanished path: the subscription outlives that round, and the lines
        // written before it could be read again arrive once, from the cursor the failed round kept.
        let url = try writeFile(name: "i.jsonl", lines: ["{\"n\":1}"])
        let pool = FileTailPool()
        let probe = TailProbe(stream: pool.increments(for: url, startingAt: 0))
        await probe.start()
        pool.tick()
        _ = await probe.collect(max: 1, timeout: 2)

        try appendLine("{\"n\":2}", to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        pool.tick()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        pool.tick()

        let increments = await probe.collect(max: 2, timeout: 2)
        #expect(increments.map(\.lines) == [["{\"n\":2}"]])
    }

    @Test
    func truncatedFileResetsAndReplays() async throws {
        let url = try writeFile(name: "d.jsonl", lines: ["{\"n\":1}", "{\"n\":2}"])
        let pool = FileTailPool()
        let stream = pool.increments(for: url, startingAt: 0)
        let probe = TailProbe(stream: stream)
        await probe.start()
        pool.tick()
        _ = await probe.collect(max: 1, timeout: 2)

        // Truncated and rewritten with shorter content: offset resets to zero and rereads, replayed lines are delivered as is.
        try Data("{\"n\":9}\n".utf8).write(to: url)
        pool.tick()
        let increments = await probe.collect(max: 1, timeout: 2)
        #expect(increments.map(\.lines) == [["{\"n\":9}"]])
    }

    @Test
    func subscriptionStartPositionControlsCatchUpReplay() async throws {
        // Start = cursor: share the existing tracking; from the next tick on, both sides get a copy of new lines, old lines are not replayed.
        let atCursorURL = try writeFile(name: "e.jsonl", lines: ["{\"n\":1}"])
        let atCursorPool = FileTailPool()
        let atCursorFirst = TailProbe(stream: atCursorPool.increments(for: atCursorURL, startingAt: 0))
        await atCursorFirst.start()
        atCursorPool.tick()
        _ = await atCursorFirst.collect(max: 1, timeout: 2)

        let cursor = UInt64(Data("{\"n\":1}\n".utf8).count)
        let atCursorSecond = TailProbe(
            stream: atCursorPool.increments(for: atCursorURL, startingAt: cursor))
        await atCursorSecond.start()
        try appendLine("{\"n\":2}", to: atCursorURL)
        atCursorPool.tick()

        let atCursorFirstLines = await atCursorFirst.collect(max: 1, timeout: 2)
        let atCursorSecondLines = await atCursorSecond.collect(max: 1, timeout: 2)
        #expect(atCursorFirstLines.map(\.lines) == [["{\"n\":2}"]])
        #expect(atCursorSecondLines.map(\.lines) == [["{\"n\":2}"]])

        // Start behind the cursor: read [0, cursor) once, then join the live fan-out; whichever arrives first does not receive lines twice.
        let behindURL = try writeFile(name: "f.jsonl", lines: ["{\"n\":1}", "{\"n\":2}"])
        let behindPool = FileTailPool()
        let behindFirst = TailProbe(stream: behindPool.increments(for: behindURL, startingAt: 0))
        await behindFirst.start()
        behindPool.tick()
        _ = await behindFirst.collect(max: 1, timeout: 2)

        let behindSecond = TailProbe(stream: behindPool.increments(for: behindURL, startingAt: 0))
        await behindSecond.start()
        try appendLine("{\"n\":3}", to: behindURL)
        behindPool.tick()

        let replayed = await behindSecond.collect(max: 3, timeout: 3)
        #expect(replayed.map(\.lines).flatMap { $0 } == ["{\"n\":1}", "{\"n\":2}", "{\"n\":3}"])
        let replayEcho = await behindFirst.collect(max: 1, timeout: 1)
        #expect(replayEcho.map(\.lines) == [["{\"n\":3}"]])

        // Start ahead of the cursor: the first-round tick gate sits at the request position and clears once passed; later new lines are no longer filtered.
        let aheadURL = try writeFile(name: "g.jsonl", lines: ["{\"n\":1}", "{\"n\":2}", "{\"n\":3}"])
        let aheadPool = FileTailPool()
        let reader = TailProbe(stream: aheadPool.increments(for: aheadURL, startingAt: 0))
        await reader.start()
        let lastLineStart = UInt64(Data("{\"n\":1}\n{\"n\":2}\n".utf8).count)
        let gated = TailProbe(stream: aheadPool.increments(for: aheadURL, startingAt: lastLineStart))
        await gated.start()

        aheadPool.tick()
        let aheadAll = await reader.collect(max: 1, timeout: 2)
        let aheadGated = await gated.collect(max: 1, timeout: 2)
        #expect(aheadAll.map(\.lines) == [["{\"n\":1}", "{\"n\":2}", "{\"n\":3}"]])
        #expect(aheadGated.map(\.lines) == [["{\"n\":3}"]])

        try appendLine("{\"n\":4}", to: aheadURL)
        aheadPool.tick()
        let ungated = await gated.collect(max: 1, timeout: 2)
        #expect(ungated.map(\.lines) == [["{\"n\":4}"]])
    }

    @Test
    func catchUpPreservesLinesAcrossChunkBoundaries() async throws {
        // A single line spanning the 256 KiB chunk boundary: backfill must stitch the partial line back into one complete line, with no loss and no duplication.
        let bigLine = String(repeating: "a", count: 300_000)
        let url = try writeFile(name: "h.jsonl", lines: [bigLine, "tail"])
        let pool = FileTailPool()
        let first = TailProbe(stream: pool.increments(for: url, startingAt: 0))
        await first.start()
        pool.tick()
        _ = await first.collect(max: 1, timeout: 2)

        let second = TailProbe(stream: pool.increments(for: url, startingAt: 0))
        await second.start()
        let increments = await second.collect(max: 1, timeout: 5)
        let lines = increments.flatMap(\.lines)
        #expect(lines.count == 2)
        #expect(lines.first?.count == bigLine.count)
        #expect(lines.last == "tail")
    }

    @Test
    func endJoinSubscriberReceivesOnlyPostSubscriptionLines() async throws {
        let url = try writeFile(name: "h.jsonl", lines: ["{\"n\":1}", "{\"n\":2}"])
        let pool = FileTailPool()

        // Tail sentinel: the first subscription builds tracking at the current file length — existing content is not replayed.
        let tail = TailProbe(stream: pool.increments(for: url, startingAt: FileTailStart.joinAtEnd))
        await tail.start()
        pool.tick()
        let existing = await tail.collect(max: 1, timeout: 1)
        #expect(existing.isEmpty)

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"n\":3}\n".utf8))
        try handle.close()
        pool.tick()
        let increments = await tail.collect(max: 1, timeout: 2)
        #expect(increments.map(\.lines) == [["{\"n\":3}"]])
    }

    /// One probe per stream (AsyncStream is single-consumer).
    actor TailProbe {
        private let stream: AsyncStream<FileLineIncrement>
        private var collected: [FileLineIncrement] = []
        private var isFinished = false
        private var pump: Task<Void, Never>?

        init(stream: AsyncStream<FileLineIncrement>) {
            self.stream = stream
        }

        func start() {
            guard pump == nil else { return }
            pump = Task { [weak self, stream] in
                for await increment in stream {
                    await self?.record(increment)
                }
                await self?.markFinished()
            }
        }

        private func record(_ increment: FileLineIncrement) {
            collected.append(increment)
        }

        private func markFinished() {
            isFinished = true
        }

        /// Take the collected increments (races with the timeout fallback: when max is not reached, waits until timeout or stream termination).
        func collect(max: Int, timeout: TimeInterval) async -> [FileLineIncrement] {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if collected.count >= max || isFinished { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            let taken = collected
            collected = []
            return taken
        }

        func waitForFinish(timeout: TimeInterval) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if isFinished { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return isFinished
        }
    }
}
