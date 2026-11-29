import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

@MainActor
@Suite("HomeStatsCoordinator")
struct HomeStatsCoordinatorTests {

    @Test
    func startPublishesCurrentSnapshotWithoutAnySyncCompletion() async throws {
        let store = TestUsageStatsStore(monthly: MonthlyUsageStats(tokenTotalCount: 3_300_000, promptCount: 7))
        let (stream, _) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingOldest(1))
        let homeStats = HomeStatsCoordinator(store: store, completions: stream)

        homeStats.start()
        await waitFor { homeStats.monthlyStats != nil }

        #expect(homeStats.monthlyStats?.promptCount == 7)
    }

    @Test
    func readFailureKeepsPreviouslyPublishedSnapshot() async throws {
        let store = TestUsageStatsStore(monthly: MonthlyUsageStats(promptCount: 5))
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingOldest(1))
        let homeStats = HomeStatsCoordinator(store: store, completions: stream)
        homeStats.start()
        await waitFor { homeStats.monthlyStats != nil }
        let lastGood = homeStats.monthlyStats

        await store.setShouldFail(true)
        continuation.yield(())
        try await Task.sleep(for: .milliseconds(50))

        #expect(homeStats.monthlyStats == lastGood)
    }
}

@MainActor
private func waitFor(
    _ condition: @MainActor () -> Bool,
    timeout: TimeInterval = 2
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            Issue.record("waitFor timed out")
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
}
