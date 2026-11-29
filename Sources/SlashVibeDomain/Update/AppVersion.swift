import Foundation

/// Three-segment numeric App version (major.minor.patch), with the same representation as `CFBundleShortVersionString`.
/// The wire and manifest fields remain String; this type owns only the parsing semantics for "comparison",
/// shared by the planner threshold and the strict software-update comparison, to avoid two parsers drifting apart.
/// Returns nil on parse failure, and the caller handles it by its own failure policy (the planner treats it as not meeting the threshold).
public struct AppVersion: Sendable, Equatable, Comparable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for (a, b) in zip([lhs.major, lhs.minor, lhs.patch], [rhs.major, rhs.minor, rhs.patch]) where a != b {
            return a < b
        }
        return false
    }
}
