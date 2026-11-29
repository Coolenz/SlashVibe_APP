import Foundation

/// Ordering modes of the device Session list (three selectable, default "Freshness first").
/// rawValue is written into user preferences, so renaming needs a migration.
public enum AgentSessionOrdering: String, CaseIterable, Sendable {
    /// Needs attention first: ERROR → WAITING → READY → WORKING → IDLE → UNKNOWN, within a tier by most recent effective activity.
    case needsYouFirst
    /// Freshness first: fresh group (≤8, fixed by trigger time, expires after 12 hours) → regular group (by most recent effective activity).
    case freshness
    /// By latest activity: most recent effective activity first, and the same session moves at most once within 10 seconds.
    case newestResponse

    public static let `default`: AgentSessionOrdering = .freshness
}
