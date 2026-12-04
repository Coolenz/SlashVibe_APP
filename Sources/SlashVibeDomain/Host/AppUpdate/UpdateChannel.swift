import Foundation

/// Update channel. Decided at build time by HostEnvironment; Domain carries only the semantics.
public enum UpdateChannel: String, Sendable, Codable, Equatable {
    case prod, qas
}
