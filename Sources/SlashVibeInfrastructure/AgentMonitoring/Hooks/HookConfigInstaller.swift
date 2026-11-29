import SlashVibeDeviceProtocols
import Foundation

/// Hook config installer — pure functions that mutate per-provider config files.
///
/// Writes / removes SlashVibe's managed hook entries to/from the provider config. sanitize clears SlashVibe entries of every generation (including historical ones) by the `markerNamespace`
/// prefix and keeps third-party hooks. install is idempotent.
/// Does not touch the file system (backup and read/write are performed by the caller).
public enum HookConfigInstaller {

    /// Marker namespace prefix of SlashVibe managed hooks. sanitize clears current and historical entries by this prefix
    /// (e.g. the older-generation `# slashvibe-claude-code-bridge`) to avoid old and new generations coexisting and double delivery; third-party hooks
    /// do not contain this prefix and are unaffected.
    public static let markerNamespace = "# slashvibe-"

    // MARK: - command generation

    /// `'<relayPath>' --source <source> --socket-path '<socketPath>' [--blocking] <marker>`
    /// (The marker carries its own `#` prefix, so it reads like a comment in the provider config file.)
    public static func command(for event: ManagedHookEvent, spec: HookCommandSpec) -> String {
        var cmd = "'\(spec.relayPath)' --source \(spec.source) --socket-path '\(spec.socketPath)'"
        if event.blocking { cmd += " --blocking" }
        cmd += " \(spec.marker)"
        return cmd
    }

    // MARK: - install

    public static func installConfig(
        existingData: Data?,
        command spec: HookCommandSpec,
        events: [ManagedHookEvent],
        format: HookProviderConfigFormat
    ) -> HookConfigMutation {
        let root = parseRoot(existingData) ?? [:]
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]

        // Phase 1: sanitize existing events (remove managed hooks of every generation carrying the SlashVibe namespace marker, keep third-party)
        hooks = sanitizeAll(hooks: hooks, format: format)

        // Phase 2: append managed events
        for event in events {
            let sanitized = sanitizeEvent(
                hooks: (hooks[event.eventName] as? [Any]) ?? [],
                format: format
            )
            let managedEntry = managedHookEntry(for: event, spec: spec, format: format)
            hooks[event.eventName] = sanitized + [managedEntry]
        }

        var newRoot = root
        newRoot["hooks"] = hooks
        guard let contents = serialize(newRoot) else {
            return HookConfigMutation(contents: existingData, changed: false, managedHooksPresent: false)
        }
        let changed = contents != (existingData ?? Data())
        return HookConfigMutation(contents: contents, changed: changed, managedHooksPresent: true)
    }

    // MARK: - per-provider managed event catalog

    /// The 11 Claude managed events. matcher `".*"` is for tool/agent_type events, `""` for events without a matcher.
    ///
    /// Only PermissionRequest is blocking (must return approve/deny). UserPromptSubmit / Stop share the same
    /// lesson as Codex: the app only observes and does not reply, and blocking would make the relay wait until the hook timeout (30s),
    /// stalling for the full 30s on every prompt submission / every turn end.
    public static let claudeManagedEvents: [ManagedHookEvent] = [
        .init(eventName: "SessionStart",         matcher: "",   timeout: 30,     blocking: false),
        .init(eventName: "UserPromptSubmit",     matcher: nil,  timeout: 30,     blocking: false),
        .init(eventName: "PreToolUse",            matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "PermissionRequest",    matcher: ".*", timeout: 86400,  blocking: true),
        .init(eventName: "Elicitation",          matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "ElicitationResult",    matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "PostToolUse",          matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "PostToolUseFailure",   matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "SubagentStart",        matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "SubagentStop",         matcher: ".*", timeout: 30,     blocking: false),
        .init(eventName: "Stop",                 matcher: nil,  timeout: 30,     blocking: false),
        .init(eventName: "StopFailure",          matcher: "",   timeout: 30,     blocking: false),
        .init(eventName: "SessionEnd",           matcher: "",   timeout: 30,     blocking: false),
    ]

    /// The 8 Codex managed events. Only PermissionRequest needs blocking (must return approve/deny).
    /// UserPromptSubmit / Stop are non-blocking: the app only observes these events and need not return a response;
    /// blocking would make the relay wait for a 45s timeout.
    ///
    /// Deliberately **does not manage SessionEnd** (verified): the desktop client
    /// fires SessionEnd on every session switch, and configuring that hook makes Codex run its session wrap-up flow on the switch path,
    /// making switching noticeably slower (the relay is already ~10ms; the cost is on the Codex side). Session-end cleanup is backstopped by
    /// liveness (expiry) + rollout archive detection (file moved into archived_sessions → sessionEnded).
    public static let codexManagedEvents: [ManagedHookEvent] = [
        .init(eventName: "SessionStart",         matcher: "",   timeout: 45,    blocking: false),
        .init(eventName: "UserPromptSubmit",     matcher: nil,  timeout: 45,    blocking: false),
        .init(eventName: "PreToolUse",           matcher: ".*", timeout: 45,    blocking: false),
        .init(eventName: "PostToolUse",          matcher: ".*", timeout: 45,    blocking: false),
        .init(eventName: "PermissionRequest",    matcher: ".*", timeout: 3600,  blocking: true),
        .init(eventName: "SubagentStart",        matcher: ".*", timeout: 45,    blocking: false),
        .init(eventName: "SubagentStop",         matcher: ".*", timeout: 45,    blocking: false),
        .init(eventName: "Stop",                 matcher: nil,  timeout: 45,    blocking: false),
    ]

    // MARK: - uninstall

    /// Remove all managed hooks of the SlashVibe namespace (including historical generations), keep third-party. Idempotent.
    /// When the hooks table becomes empty the whole `hooks` key is removed; when the root object becomes empty, contents returns nil (the caller can delete the file).
    public static func uninstallConfig(
        existingData: Data?,
        format: HookProviderConfigFormat
    ) -> HookConfigMutation {
        guard let root = parseRoot(existingData), root["hooks"] is [String: Any] else {
            return HookConfigMutation(contents: existingData, changed: false, managedHooksPresent: false)
        }
        var newRoot = root
        let sanitized = sanitizeAll(hooks: root["hooks"] as? [String: Any] ?? [:], format: format)
        if sanitized.isEmpty {
            newRoot.removeValue(forKey: "hooks")
        } else {
            newRoot["hooks"] = sanitized
        }
        guard !newRoot.isEmpty else {
            return HookConfigMutation(contents: nil, changed: true, managedHooksPresent: false)
        }
        guard let contents = serialize(newRoot) else {
            return HookConfigMutation(contents: existingData, changed: false, managedHooksPresent: true)
        }
        return HookConfigMutation(
            contents: contents,
            changed: contents != (existingData ?? Data()),
            managedHooksPresent: false
        )
    }

    // MARK: - sanitize (remove only hooks carrying the marker, keep third-party)

    private static func sanitizeAll(
        hooks: [String: Any],
        format: HookProviderConfigFormat
    ) -> [String: Any] {
        var result: [String: Any] = [:]
        for (event, entries) in hooks {
            let sanitized = sanitizeEvent(hooks: entries as? [Any] ?? [], format: format)
            if !sanitized.isEmpty { result[event] = sanitized }
        }
        return result
    }

    private static func sanitizeEvent(
        hooks: [Any],
        format: HookProviderConfigFormat
    ) -> [Any] {
        switch format {
        case .grouped:
            // entries = [{matcher, hooks:[{type,command,timeout}]}]
            return hooks.compactMap { entry in
                guard var group = entry as? [String: Any], let groupHooks = group["hooks"] as? [Any] else {
                    return entry // non-standard structure, keep as-is (third-party)
                }
                let kept = groupHooks.filter { !commandContainsMarker($0) }
                if kept.isEmpty { return nil } // group emptied → remove
                group["hooks"] = kept
                return group
            }
        case .pluginFiles:
            preconditionFailure("pluginFiles format has no hooks JSON")
        }
    }

    private static func commandContainsMarker(_ hook: Any) -> Bool {
        guard let dict = hook as? [String: Any],
              let command = dict["command"] as? String else { return false }
        return command.contains(markerNamespace)
    }

    // MARK: - managed hook entry generation

    private static func managedHookEntry(
        for event: ManagedHookEvent,
        spec: HookCommandSpec,
        format: HookProviderConfigFormat
    ) -> Any {
        let command = Self.command(for: event, spec: spec)
        switch format {
        case .grouped:
            return [
                "matcher": event.matcher ?? "",
                "hooks": [
                    ["type": "command", "command": command, "timeout": event.timeout] as [String: Any],
                ] as [Any],
            ] as [String: Any]
        case .pluginFiles:
            preconditionFailure("pluginFiles format has no hooks JSON")
        }
    }

    // MARK: - JSON helpers

    private static func parseRoot(_ data: Data?) -> [String: Any]? {
        guard let data, !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static func serialize(_ root: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(root) else { return nil }
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
}
