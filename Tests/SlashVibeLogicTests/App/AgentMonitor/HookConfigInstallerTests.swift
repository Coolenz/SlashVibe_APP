import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeInfrastructure

/// HookConfigInstaller pure-function tests: managed event writes, namespace sanitize (including cleanup of old generations), idempotence.
@Suite struct HookConfigInstallerTests {

    private let spec = HookCommandSpec(
        relayPath: "/Applications/SlashVibe.app/Contents/Resources/Helpers/hook-relay",
        socketPath: "/tmp/test-claude-code.sock",
        source: "claude",
        marker: "# slashvibe-claude-managed"
    )

    private func event(_ name: String, blocking: Bool = false) -> ManagedHookEvent {
        .init(eventName: name, matcher: ".*", timeout: 30, blocking: blocking)
    }

    /// All command strings of an event in the grouped format.
    private func commands(for eventName: String, in data: Data) throws -> [String] {
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: Any])
        let groups = try #require(hooks[eventName] as? [Any])
        var commands: [String] = []
        for group in groups {
            guard let groupHooks = (group as? [String: Any])?["hooks"] as? [Any] else { continue }
            for hook in groupHooks {
                if let command = (hook as? [String: Any])?["command"] as? String {
                    commands.append(command)
                }
            }
        }
        return commands
    }

    @Test
    func installAddsManagedEventsInGroupedFormat() throws {
        let mutation = HookConfigInstaller.installConfig(
            existingData: nil,
            command: spec,
            events: [event("PreToolUse"), event("PermissionRequest", blocking: true)],
            format: .grouped
        )
        #expect(mutation.changed)
        #expect(mutation.managedHooksPresent)

        let contents = try #require(mutation.contents)
        let preToolUse = try commands(for: "PreToolUse", in: contents)
        #expect(preToolUse.count == 1)
        #expect(preToolUse[0].contains("'\(spec.relayPath)'"))
        #expect(preToolUse[0].contains("--source claude"))
        #expect(preToolUse[0].contains("--socket-path '\(spec.socketPath)'"))
        #expect(!preToolUse[0].contains("--blocking"))
        // the marker already carries #, so the command must not produce a double #
        #expect(preToolUse[0].hasSuffix("# slashvibe-claude-managed"))
        #expect(!preToolUse[0].contains("# #"))

        let permission = try commands(for: "PermissionRequest", in: contents)
        #expect(permission.count == 1)
        #expect(permission[0].contains("--blocking"))
    }

    @Test
    func sanitizeRemovesAllSlashvibeGenerationsAndKeepsThirdParty() throws {
        // The claude-code-bridge generation coexists with a third-party hook tool on the same event
        let legacyGroup: [String: Any] = [
            "matcher": ".*",
            "hooks": [
                ["type": "command",
                 "command": "\"/old/AgentMonitor/hooks/claude-code-bridge\" # slashvibe-claude-code-bridge",
                 "timeout": 30]
            ] as [Any],
        ]
        let thirdPartyGroup: [String: Any] = [
            "matcher": "*",
            "hooks": [
                ["type": "command", "command": "/bin/sh -c 'third-party-bridge --source claude'"]
            ] as [Any],
        ]
        let existing = try JSONSerialization.data(withJSONObject: [
            "hooks": ["PreToolUse": [legacyGroup, thirdPartyGroup]]
        ])

        let mutation = HookConfigInstaller.installConfig(
            existingData: existing,
            command: spec,
            events: [event("PreToolUse")],
            format: .grouped
        )

        let contents = try #require(mutation.contents)
        let result = try commands(for: "PreToolUse", in: contents)
        #expect(result.count == 2) // third party + new-generation managed
        #expect(result.contains { $0.contains("third-party-bridge") })
        #expect(result.contains { $0.contains("# slashvibe-claude-managed") })
        #expect(!result.contains { $0.contains("claude-code-bridge") })
    }

    @Test
    func legacyOnlyEventIsRemovedEntirelyWhenNotManaged() throws {
        // an event installed by an old generation and no longer managed by the new catalog -> the whole key is removed, leaving no empty group
        let legacyGroup: [String: Any] = [
            "matcher": "",
            "hooks": [
                ["type": "command",
                 "command": "\"/old/AgentMonitor/hooks/claude-code-bridge\" # slashvibe-claude-code-bridge",
                 "timeout": 30]
            ] as [Any],
        ]
        let existing = try JSONSerialization.data(withJSONObject: [
            "hooks": ["StopFailure": [legacyGroup]]
        ])

        let mutation = HookConfigInstaller.installConfig(
            existingData: existing,
            command: spec,
            events: [event("PreToolUse")],
            format: .grouped
        )

        let contents = try #require(mutation.contents)
        let root = try #require(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let hooks = try #require(root["hooks"] as? [String: Any])
        #expect(hooks["StopFailure"] == nil)
        #expect(hooks["PreToolUse"] != nil)
    }

    @Test
    func reinstallOverIdenticalConfigIsNoOp() throws {
        let events = [event("PreToolUse"), event("PermissionRequest", blocking: true)]
        let first = HookConfigInstaller.installConfig(
            existingData: nil, command: spec, events: events, format: .grouped
        )
        let second = HookConfigInstaller.installConfig(
            existingData: first.contents, command: spec, events: events, format: .grouped
        )
        #expect(!second.changed)
        #expect(second.contents == first.contents)
    }

    @Test
    func claudeElicitationHooksObserveWithoutBlockingOrAnswering() throws {
        let result = HookConfigInstaller.installConfig(
            existingData: nil, command: spec,
            events: HookConfigInstaller.claudeManagedEvents, format: .grouped
        )
        let contents = try #require(result.contents)
        for name in ["Elicitation", "ElicitationResult"] {
            let installed = try commands(for: name, in: contents)
            #expect(installed.count == 1)
            #expect(!installed[0].contains("--blocking"))
            #expect(!installed[0].contains("hookSpecificOutput"))
        }
        #expect(HookConfigInstaller.claudeManagedEvents.filter(\.blocking).map(\.eventName) == ["PermissionRequest"])
    }
}
