import Foundation

/// Session display window across agents — the quantified value of the freshness narrowing (design/perception.md "Display formula"):
/// inactive sessions outside the window do not enter the discovery window, are evicted when over-age, and must not be revived from a tombstone via `.alive`.
/// Held by Domain: Infrastructure ingress (discovery / eviction) and Application liveness
/// reduction (the revival gate) must take values from the same source. Provider-specific file-naming predicates are not here.
public enum AgentMonitorConstants {

    /// Debug internal testing relaxes it to 7 days (to verify the admission / eviction / revival path for sessions from several days ago),
    /// and Release keeps 24h.
    #if DEBUG
    public static let recentSessionWindow: TimeInterval = 7 * 24 * 60 * 60
    #else
    public static let recentSessionWindow: TimeInterval = 24 * 60 * 60
    #endif

    /// Probe cadence (seconds): the Composition liveness tick (`claude.liveness` /
    /// `codex.liveness`) registers by this; hold window = (tolerated absences + 1) × this cadence
    /// (the extra beat absorbs intra-batch ordering within the same beat and cadence jitter).
    public static let probeInterval: TimeInterval = 3

    /// Activity window: how long a session stays present after the last direct activity. Sessions inside a probe gap (rollout
    /// rename, lsof jitter) do not flicker out; beyond it absence wrap-up is allowed — a working
    /// card left by a CLI crash lingers at most for this window.
    public static let activityWindow: TimeInterval = 5 * 60

    /// Manifest cap (per provider): the source delivers the top-N by descending activity key, truncated directly on the SQL / enumeration
    /// side, so the full on-disk set never enters the process. Manifest = display range (top-24 within the window) = follow-read
    /// range — boundedness is provided by the manifest cap, with no separate follow-read cap. When the delivered count hits the cap the source logs
    /// a truncation log (a scale assumption hitting the limit is visible and discoveries are not silently dropped).
    public static let manifestLimit = 24
}
