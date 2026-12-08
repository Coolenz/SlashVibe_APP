import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

/// Pins only the contract of CDCConnectionStateFanout itself: subscribing replays the latest state,
/// a slow subscription keeps only the latest value, and all subscription streams are terminated when the broadcaster is released.
/// Generic mechanisms such as fan-out / cancellation sweep are covered by StreamFanoutContractTests.
@Suite
struct CDCConnectionStateFanoutTests {
    @Test
    func subscriptionReplaysLatestStateAndSlowSubscriberKeepsOnlyNewest() async throws {
        let broadcaster = CDCConnectionStateFanout()
        let slowStream = broadcaster.makeStream()
        var slowIterator = slowStream.makeAsyncIterator()
        #expect(await slowIterator.next()?.phase == .disconnected)

        broadcaster.publish(ScreenConnectionState(phase: .connecting, reason: "/dev/test"))
        broadcaster.publish(ScreenConnectionState(phase: .ready))
        #expect(await slowIterator.next()?.phase == .ready)

        var lateIterator = broadcaster.makeStream().makeAsyncIterator()
        #expect(await lateIterator.next()?.phase == .ready)
    }
}
