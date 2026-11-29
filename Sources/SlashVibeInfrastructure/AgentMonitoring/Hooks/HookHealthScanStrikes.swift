import Foundation
import SlashVibeDeviceProtocols

/// Failure counting and auto-off decision for hook health patrol (pure decision, no IO; patrol orchestration lives with the caller).
///
/// Healthy resets the count, unhealthy accumulates; a provider whose consecutive failures reach the threshold triggers auto-off and has its tally cleared —
/// auto-off is a one-time ruling (once off, consent is removed and it does not enter the next tick), and clearing the tally ensures leftover
/// counts do not immediately trigger again after the user re-enables it.
public struct HookHealthScanStrikes: Sendable, Equatable {
    private(set) var strikes: [String: Int]
    public let autoDisableThreshold: Int

    public init(autoDisableThreshold: Int = 2) {
        self.strikes = [:]
        self.autoDisableThreshold = autoDisableThreshold
    }

    /// Records unhealthy providers after a tick's recheck. Returns the providers whose consecutive failures reach the threshold and whose switch should be auto-turned-off;
    /// providers absent this tick are considered recovered and their counts reset.
    @discardableResult
    public mutating func recordUnhealthy(providers: [String]) -> [String] {
        let unhealthy = Set(providers)
        for provider in strikes.keys where !unhealthy.contains(provider) {
            strikes[provider] = nil
        }
        var toDisable: [String] = []
        for provider in providers {
            let count = (strikes[provider] ?? 0) + 1
            if count >= autoDisableThreshold {
                strikes[provider] = nil
                toDisable.append(provider)
            } else {
                strikes[provider] = count
            }
        }
        return toDisable
    }

    public mutating func removeAll() {
        strikes.removeAll()
    }
}
