import Foundation
import Testing

/// Waits until `condition` holds and returns true; when it does not hold within `timeout`, records an issue in the
/// running test, at the line that waits, and returns false. The issue names `what` when a test passes it: what the
/// observer of its layer would see. The condition is the wait, polled every 10 ms: a test never waits for a fixed
/// time (docs/architecture/testing.md "Writing a test").
///
/// The issue is the report, so the result is a test's to drop. A test whose next steps need the state requires it
/// (`try #require(await eventuallyHolds(...))`) and stops when it is false.
///
/// A file that calls it imports Testing: the waiting line is read at the call, by `#_sourceLocation`, a macro of that module.
@discardableResult
func eventuallyHolds(
    _ what: String = "",
    timeout: Duration = .seconds(5),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @escaping @Sendable () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        if clock.now >= deadline {
            Issue.record(
                "Condition did not hold within \(timeout)\(what.isEmpty ? "" : ": \(what)")",
                sourceLocation: sourceLocation)
            return false
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
