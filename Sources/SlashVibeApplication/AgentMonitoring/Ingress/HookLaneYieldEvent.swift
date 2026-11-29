import Foundation
import SlashVibeDomain

/// Hook lane yield diagnostic event (Composition consumes it into the agent log).
///
/// Codex GUI and auto-review CLI hooks return no decision and create no hook card.
/// This event records the yield for diagnostics, not for presentation.
public struct HookLaneYieldEvent: Sendable, Equatable {
    public let sessionID: SessionID

    /// Yielded keys may be unbound: new requests are filtered before the tool binder.
    public let requestKeys: [String]

    /// Session surface at yield time. `unknown` marks the pre-registration race
    /// window (CLI fallback in terminal); the Composition log quantifies its hit rate.
    public let surface: SessionSurface

    public init(sessionID: SessionID, requestKeys: [String], surface: SessionSurface) {
        self.sessionID = sessionID
        self.requestKeys = requestKeys
        self.surface = surface
    }
}
