import Foundation

/// Single session snapshot (one user-visible mutation → one commit; no emission if equivalent).
/// Replaces the old four @Published snapshots; audio level is a high-frequency continuous signal, goes through a separate stream, and does not enter the snapshot.
public struct VoiceSessionSnapshot: Sendable, Equatable {
    public var state: VoiceSessionState
    public var pushToTalkMode: PushToTalkMode?
    /// Transient completion/failure hint ("Pasted", "Copied to clipboard", "No speech detected", "Recording failed").
    /// Structured outcome/failure goes to the diagnostics/statistics layer and does not enter this snapshot.
    public var userMessage: UserFacingMessage?

    public init(
        state: VoiceSessionState,
        pushToTalkMode: PushToTalkMode? = nil,
        userMessage: UserFacingMessage? = nil
    ) {
        self.state = state
        self.pushToTalkMode = pushToTalkMode
        self.userMessage = userMessage
    }

    public static let idle = VoiceSessionSnapshot(state: .idle, pushToTalkMode: nil, userMessage: nil)
}
