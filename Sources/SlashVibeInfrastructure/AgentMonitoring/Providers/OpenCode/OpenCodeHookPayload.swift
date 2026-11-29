import Foundation

/// A frame delivered by the OpenCode server plugin via the relay: raw event envelope + plugin-filled fields.
///
/// The relay fills the plugin-side fields (session id, turn id, working directory) before the frame leaves the OpenCode process. `cwd` is at the top level because the relay's context allowlist takes the
/// working directory from payload `cwd` (`AgentBridgeMain.buildContext`).
struct OpenCodeHookPayload: Decodable {
    /// Event id (`evt_…`); the plugin has already de-duplicated by it.
    let id: String
    let type: String
    /// Event publication time (Unix milliseconds).
    let created: Double
    let data: HookJSON
    let cwd: String?
    let slashvibe: Supplement?

    /// Fields the plugin maintains per session and fills in per frame; the event itself does not carry them, and some cannot be recovered after a plugin reload (all nullable).
    struct Supplement: Decodable {
        /// The `created` (milliseconds, decimal string) of the session's most recent `session.execution.started`.
        let turnKey: String?
        /// The `session.tool.input.started.name` for the same tool `id` (for tool events only).
        let toolName: String?
        /// Parent session id of a child session; non-empty means this frame comes from a subagent session.
        let parentSessionID: String?
        /// The parent session's current `turnKey` (for child-session frames only).
        let parentTurnKey: String?
        /// Raw text of this turn's user submission: the plugin attaches the user items of `session.inbox.enqueued` in FIFO order to
        /// the following `session.execution.started`.
        let promptText: String?
        /// Body of this session's most recent `session.text.ended`, sent with the turn-end event as the completion card copy.
        let lastText: String?
    }
}

enum OpenCodeHookPayloadParser {
    static func decode(_ data: Data) throws -> OpenCodeHookPayload {
        try JSONDecoder().decode(OpenCodeHookPayload.self, from: data)
    }
}
