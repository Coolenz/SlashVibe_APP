import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

private func waitUntil(
    timeout: TimeInterval = 5,
    _ condition: @escaping () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(timeout))
    while clock.now < deadline {
        if await condition() {
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("condition not met within \(timeout)s")
}

actor ChangeCounter {
    private(set) var value = 0

    func increment() {
        value += 1
    }
}

@Suite
struct DevicePluginLogBufferTests {
    @Test
    func keepsPerPluginRingAndTagsStandardError() async throws {
        let buffer = DevicePluginLogBuffer(capacityPerPlugin: 3)
        let (events, continuation) = AsyncStream.makeStream(of: DevicePluginOutputEvent.self)
        await buffer.start(events)

        continuation.yield(
            DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["one", "two"]))
        continuation.yield(
            DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardError, lines: ["three", "four"]))
        continuation.yield(
            DevicePluginOutputEvent(pluginID: "b.beta", stream: .standardOutput, lines: ["beta"]))

        try await waitUntil { await buffer.lines("a.alpha").count == 3 }
        let lines = await buffer.lines("a.alpha")
        #expect(lines.map(\.text) == ["two", "three", "four"])
        #expect(lines.map(\.isError) == [false, true, true])
        // The buffer is isolated per plugin.
        #expect(await buffer.lines("b.beta").map(\.text) == ["beta"])
    }

    @Test
    func clearEmptiesOnePluginAndNotifiesChange() async throws {
        let buffer = DevicePluginLogBuffer()
        let (events, continuation) = AsyncStream.makeStream(of: DevicePluginOutputEvent.self)
        await buffer.start(events)
        let counter = ChangeCounter()
        let changeStream = await buffer.makeChangeStream()
        let changes = Task {
            for await _ in changeStream {
                await counter.increment()
            }
        }
        defer { changes.cancel() }

        continuation.yield(
            DevicePluginOutputEvent(pluginID: "a.alpha", stream: .standardOutput, lines: ["one"]))
        try await waitUntil { await buffer.lines("a.alpha").count == 1 }
        try await waitUntil { await counter.value >= 1 }

        let changesBeforeClear = await counter.value
        await buffer.clear("a.alpha")
        #expect(await buffer.lines("a.alpha").isEmpty)
        try await waitUntil { await counter.value > changesBeforeClear }
    }

    /// The host has exited: what is written from now on does not enter the buffer, and nothing is published for it.
    @Test
    func discardAllKeepsTheBufferEmptyAgainstLaterWrites() async throws {
        let buffer = DevicePluginLogBuffer()
        let counter = ChangeCounter()
        let changeStream = await buffer.makeChangeStream()
        let changes = Task {
            for await _ in changeStream {
                await counter.increment()
            }
        }
        defer { changes.cancel() }

        await buffer.appendHostNote("a.alpha", "one")
        try await waitUntil { await counter.value >= 1 }

        await buffer.discardAll()
        // Discarding publishes the now empty buffer; a refused write publishes nothing, so the count stays where that one leaves it.
        try await waitUntil { await counter.value >= 2 }
        let changesAfterDiscard = await counter.value
        // Plugin output and host notes enter through the same append; a host note is written synchronously, so it is known to be handled on return.
        await buffer.appendHostNote("a.alpha", "[SlashVibe] late note")
        await buffer.appendHostNote("b.beta", "late note")

        #expect(await buffer.lines("a.alpha").isEmpty)
        #expect(await buffer.lines("b.beta").isEmpty)
        #expect(await counter.value == changesAfterDiscard)
    }
}
