import Foundation

/// The agent a hook frame comes from, named by the hook configuration in the relay's `--source`. It is the provider string of
/// the agent's hook spec (`AgentProduct.hookSpec`); the bridge imports no Domain type, so the two are held together by
/// `AgentHookBridgeRelayTests`.
enum RelaySource: String, CaseIterable {
    case claude
    case codex
    case opencode
}
