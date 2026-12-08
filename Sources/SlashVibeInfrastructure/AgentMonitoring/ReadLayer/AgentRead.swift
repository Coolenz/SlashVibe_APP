import Foundation
import SlashVibeDomain

/// How a read of the files an agent program keeps ended (design/mechanisms.md "Liveness evidence source protocol"): the registry,
/// the session list or the TUI records that a channel reads. The reader states the outcome and decides nothing.
///
/// - `read`: the files were read.
/// - `missing`: the agent program has written none. This is the steady state of a user who does not use that part of the program,
///   and the reader cannot tell it from a version that keeps the files elsewhere.
/// - `unreadable`: the files are there and cannot be read; `reason` goes to the log.
/// - `notRead`: no read has happened yet, the state of an owner's snapshot port before its first reconciliation.
public enum AgentRead<Value: Sendable>: Sendable, Equatable where Value: Equatable {
    case read(Value)
    case missing
    case unreadable(reason: String)
    case notRead
}

public extension AgentRead {

    /// The value of a read; nil in the other three states.
    var value: Value? {
        guard case .read(let value) = self else { return nil }
        return value
    }

    /// Whether the files were read.
    var isRead: Bool {
        guard case .read = self else { return false }
        return true
    }

    /// The same outcome with the value transformed.
    func map<Other: Sendable>(_ transform: (Value) -> Other) -> AgentRead<Other> {
        switch self {
        case .read(let value):
            return .read(transform(value))
        case .missing:
            return .missing
        case .unreadable(let reason):
            return .unreadable(reason: reason)
        case .notRead:
            return .notRead
        }
    }

    /// The channel result of the read: the one decision behind every channel that reads the agent program's files. A read is judged
    /// by `judge`. A source the agent program has not written holds nothing, with the channel's own reliability. A source not read
    /// yet or not readable leaves the channel `silent`, so the session merges to `frozen` and no death is declared.
    func channelResult(
        reliability: ProbeSignalReliability,
        judge: (Value) -> ProbeResult
    ) -> ProbeResult {
        switch self {
        case .read(let value):
            return judge(value)
        case .missing:
            return .absent(reliability)
        case .unreadable, .notRead:
            return .silent
        }
    }

    /// Logs an unreadable read once per reason, remembered in `lastLogged`: an owner reconciles every few seconds, and a source that
    /// stays unreadable must not flood the log. `source` names the files in the log line.
    func logUnreadable(into lastLogged: inout String?, source: String) {
        guard case .unreadable(let reason) = self, reason != lastLogged else { return }
        lastLogged = reason
        SlashVibeLog.log("\(source) unreadable: \(reason)", category: .agent, level: .warning)
    }
}
