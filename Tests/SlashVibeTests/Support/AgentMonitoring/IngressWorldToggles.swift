import Foundation
import SlashVibeDomain

/// A flag a test flips between phases. Reads happen on other executors; writes are ordered by the test's phases, so no lock.
final class MutableFlag: @unchecked Sendable {
    var isSet: Bool
    init(_ isSet: Bool) { self.isSet = isSet }
}

/// `AgentAppRunStateSource` a test flips between phases: the desktop host exists while `running`.
final class MutableAppRunning: AgentAppRunStateSource, @unchecked Sendable {
    var running: Bool
    init(_ running: Bool) { self.running = running }
    func isRunning() async -> Bool { running }
    func runningHostProcess() async -> AgentHostProcess? {
        running ? AgentHostProcess(pid: 1000, launchTime: nil) : nil
    }
}

/// Counts how often a gate closure is read, from any executor.
final class ProbeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock(); defer { lock.unlock() }
        count += 1
    }
}
