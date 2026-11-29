import Foundation
import os
import SlashVibeDomain

public enum LogCategory: String, Sendable {
    case voice
    case hardware
    case agent
    case display
    case ui
    case auth
    case stats
    case update
    case devicePlugin
}

public enum SlashVibeLog {
  private static let subsystem = "com.slashvibe.desktop"

  public static func log(
    _ message: String,
    category: LogCategory,
    level: LogLevel = .info
  ) {
    #if DEBUG
    if level == .debug {
      logger(for: category).debug("\(message, privacy: .public)")
      return
    }
    #else
    if level == .debug {
      return
    }
    #endif

    switch level {
    case .debug:
      logger(for: category).debug("\(message, privacy: .public)")
    case .info:
      logger(for: category).info("\(message, privacy: .public)")
    case .notice:
      logger(for: category).notice("\(message, privacy: .public)")
    case .warning:
      logger(for: category).warning("\(message, privacy: .public)")
    case .error:
      logger(for: category).error("\(message, privacy: .public)")
    }
  }

  public static func redact(_ value: String, visiblePrefix: Int = 4, visibleSuffix: Int = 0) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "<empty>" }
    guard trimmed.count > visiblePrefix + visibleSuffix + 3 else { return "***" }

    let prefix = trimmed.prefix(visiblePrefix)
    if visibleSuffix > 0 {
      let suffix = trimmed.suffix(visibleSuffix)
      return "\(prefix)…\(suffix)"
    }
    return "\(prefix)…"
  }

  private static func logger(for category: LogCategory) -> Logger {
    Logger(subsystem: subsystem, category: category.rawValue)
  }
}
