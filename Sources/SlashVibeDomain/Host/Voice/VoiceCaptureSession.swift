import Foundation

/// Pipeline state of a recording session (public, consumed by the UI).
/// preparing covers auth / permissions / caps / target capture / audio start (including permission requests);
/// finalizing covers the handshake drain and result settlement after the user ends (including polish, publish, commit).
public enum VoiceSessionState: Sendable, Equatable {
    case idle
    case preparing    // after key down: auth / permissions / caps / target capture / audio start
    case connecting   // WS handshake (session.start → opened)
    case recording    // streaming audio
    case finalizing   // the user has ended capture; handshaking/draining, or finalized and awaiting the server result
    case failed       // error (details go through SpeechFailure + snapshot, not enum parameters)
}

/// Device PTT mode (non-nil only when triggered by board KEY1; always nil when triggered by macOS itself).
/// Decides the end trigger: tap = ends on the next key down; hold = ends on this key up.
public enum PushToTalkMode: Sendable, Equatable {
    case tap
    case hold
}

/// Carrier of mutable session state (held by the runner, single-commit snapshot).
/// Note: it does not carry a client-fabricated "session id" — the stale-event guard uses the runner's internal
/// generation counter + Task cancellation (internal to the Application layer, not in the domain model).

public struct VoiceCaptureSession: Sendable {
    public let source: PhysicalControlSourceKind
    public var state: VoiceSessionState
    /// nil = key is down (≤400ms, not yet decided).
    public var pushToTalkMode: PushToTalkMode?
    public var startedAt: Date
    /// Text result after closed (non-nil only when produced successfully).
    public var result: VoiceTranscriptResult?

    public init(
        source: PhysicalControlSourceKind,
        state: VoiceSessionState,
        pushToTalkMode: PushToTalkMode?,
        startedAt: Date,
        result: VoiceTranscriptResult? = nil
    ) {
        self.source = source
        self.state = state
        self.pushToTalkMode = pushToTalkMode
        self.startedAt = startedAt
        self.result = result
    }
}

/// Timeout wait abstraction (tests inject a continuous clock / replace the real clock).
public protocol SleepClock: Sendable {
    func sleep(for duration: Duration) async throws
}

public struct ContinuousSleepClock: SleepClock {
    private let clock = ContinuousClock()

    public init() {}

    public func sleep(for duration: Duration) async throws {
        try await clock.sleep(for: duration)
    }
}
