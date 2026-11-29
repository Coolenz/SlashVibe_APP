import Foundation

/// Pairing mechanisms a hook lane must maintain across frames: a provider declares enablement per its own hook mechanism,
/// and bridge ingress assembles the corresponding state machine accordingly (all mechanism implementations live in this directory, as pure observation transforms).
public enum HookPairingMechanism: Sendable, Hashable {
    /// Pre→Permission: pair across frames by tool name + operation content (`HookToolPermissionBinder`).
    case toolPermission
    /// Form elicitations without a request ID are paired by frame batch (`HookElicitationPairer`).
    case elicitationBatch
}
