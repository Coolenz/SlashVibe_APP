import Foundation

/// Unified log levels.
///
/// Defined in the Domain layer: the Application layer carries the level through the injected `logHandler` closure,
/// without depending directly on the log implementation of `SlashVibeInfrastructure`; `SlashVibeLog` consumes this type.
/// os_log has no warning level: `warning` and `error` are persisted with the same type, error. The only level that is persisted and not counted as a
/// failure is `notice` (the os_log default level); `info` goes to memory only and cannot be looked up afterwards.
public enum LogLevel: Sendable {
    case debug
    case info
    case notice
    case warning
    case error
}
