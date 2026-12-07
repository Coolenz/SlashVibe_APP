import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// `ReachabilityMemo` (design/mechanisms.md "Process probes"): a value memoized at one time is served to the readers within the TTL
/// and to nobody after it.
@Suite struct ReachabilityMemoTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func readerWithinTTLGetsTheMemoizedValue() {
        var memo = ReachabilityMemo<Int>()
        memo.memoize(7, now: now)

        #expect(memo.memoized(now: now) == 7)
        #expect(memo.memoized(now: now.addingTimeInterval(ReachabilityMemo<Int>.roundTTL - 0.001)) == 7)
    }

    @Test
    func readerAfterTTLGetsNothing() {
        var memo = ReachabilityMemo<Int>()
        memo.memoize(7, now: now)

        #expect(memo.memoized(now: now.addingTimeInterval(ReachabilityMemo<Int>.roundTTL)) == nil)
    }

    @Test
    func readerBeforeTheFirstValueGetsNothing() {
        var memo = ReachabilityMemo<Int>()

        #expect(memo.memoized(now: now) == nil)
    }

    @Test
    func aMemoizedValueReplacesThePreviousOne() {
        var memo = ReachabilityMemo<Int>()
        memo.memoize(7, now: now)
        memo.memoize(9, now: now.addingTimeInterval(10))

        #expect(memo.memoized(now: now.addingTimeInterval(10.5)) == 9)
    }
}
