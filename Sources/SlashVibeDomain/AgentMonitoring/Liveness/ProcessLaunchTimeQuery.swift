import Foundation

/// Three-valued result of a process launch-time query (design/perception.md "A2.4 Zombie-turn check"):
///
/// `gone` and `unknown` must be distinguishable: the former is the positive fact "the process does not exist" and can support
/// a death verdict; the latter is a failure of the query itself (permissions etc.), and the judge must conservatively skip.
public enum ProcessLaunchTimeQuery: Sendable, Equatable {
    /// The process is in the kernel process table, and its launch time is this value.
    case alive(Date)
    /// The process does not exist (no such pid).
    case gone
    /// The query failed and cannot be distinguished from "the process does not exist".
    case unknown
}
