import Foundation
import Testing

/// Waits until `condition` holds and returns true; when it does not hold within `timeout`, records an issue in the
/// running test, naming `what`, and returns false. The condition is the wait, polled every 10 ms: a test never waits
/// for a fixed time (docs/architecture/testing.md "Writing a test").
func eventuallyHolds(
    _ what: String = "",
    timeout: Duration = .seconds(5),
    _ condition: @escaping @Sendable () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
        if clock.now >= deadline {
            Issue.record("Condition did not hold within \(timeout)\(what.isEmpty ? "" : ": \(what)")")
            return false
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
