import Foundation
import SlashVibeDomain

/// Diagnostic events of the Codex IPC lane (Composition consumes them into the agent log).
///
/// The write-back delivery itself (island submission → route runtime channel) already has the three-stage pipeline of `AgentWritebackEvent`;
/// this type only covers the lane's own lifecycle: route registration, parse failure, connection reset.
/// Per the silent-policy convention, these events do not enter the user-visible UI and only go to the log.
public enum CodexIPCLaneEvent: Sendable, Equatable {

    /// A pending question was successfully bound to an IPC write-back handle and its capability upgraded.
    case routeRegistered(conversationID: String, requestKey: String)

    /// Parse failure: the question stays sourceOnly and is not retried automatically (except on connection reset).
    case resolveFailed(requestKey: String, reason: ResolveFailure)

    /// IPC connection dropped: removedRouteCount routes were revoked and downgraded to sourceOnly.
    case connectionReset(removedRouteCount: Int)

    /// IPC connection dropped while the lane was suspended: nothing was revoked, because deactivation has already revoked every route;
    /// resume resolves the latest snapshot again.
    case connectionResetIgnored

    public enum ResolveFailure: Sendable, Equatable {
        /// Channel-layer failure (socket missing / snapshot timeout / handshake failure, etc.).
        case port(CodexIPCReplyError)

        /// The snapshot has no pending request whose questionKey set matches exactly
        /// (CLI session / already answered elsewhere / subagent turn).
        case questionMismatch

        /// The restoreMessage of an async-question steer needs a cwd, but the presence working directory is missing
        /// (neither the rollout session_meta nor the hook context provided it).
        case missingWorkingDirectory

        /// The inputID is already held by another live channel, and registration was rejected.
        case routeConflict
    }
}
