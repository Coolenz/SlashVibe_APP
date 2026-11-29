import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
import SlashVibeApplication
import SlashVibeInfrastructure

@Suite struct HookEventTimingTests {
    @Test(arguments: ["2026-09-28T02:56:33Z", "2026-09-28T02:56:33.535Z"])
    func contextRoundTripPreservesEventTime(timestamp: String) throws {
        let data = Data("{\"captured_at\":\"\(timestamp)\"}".utf8)
        let context = try JSONDecoder().decode(HookInvocationContext.self, from: data)
        let expected = try Date(timestamp, strategy: .iso8601)
        #expect(abs(context.capturedAt.timeIntervalSince(expected)) < 0.001)
        let encoded = try JSONEncoder().encode(context)
        let decoded = try JSONDecoder().decode(HookInvocationContext.self, from: encoded)
        #expect(abs(decoded.capturedAt.timeIntervalSince(expected)) < 0.001)
    }

    @Test(arguments: [true, false])
    func sameSecondClaudeHookAndTranscriptKeepTurnRunning(hookFirst: Bool) throws {
        let sessionID = SessionID(product: .claudeCode, productSessionID: "same-second")
        let actualStart = try Date("2026-09-28T02:56:33.535Z", strategy: .iso8601)
        // Compatible with an already-deployed whole-second relay; host time is taken from the on-site process start value.
        let context = try JSONDecoder().decode(
            HookInvocationContext.self,
            from: Data("{\"captured_at\":\"2026-09-28T02:56:33Z\"}".utf8)
        )
        func hook(_ json: String) throws -> [AgentObservation] {
            try ClaudeObservationAdapter.observations(
                frameID: "timing-frame", payload: Data(json.utf8), context: context,
                deliveryMode: .fireAndForget, observedAt: actualStart
            ).get()
        }
        let hookStart = try hook("""
        {"hook_event_name":"UserPromptSubmit","session_id":"same-second",\
        "prompt_id":"turn","prompt":"run"}
        """)
        let transcriptStart = ClaudeTranscriptParser.parse(
            line: """
            {"type":"user","promptId":"turn","message":{"content":"run"},\
            "timestamp":"2026-09-28T02:56:33.535Z"}
            """,
            sessionID: sessionID, observedAt: actualStart.addingTimeInterval(3)
        ).observations
        let discovery = AgentObservation(
            sessionID: sessionID, occurredAt: actualStart, observedAt: actualStart,
            evidence: .persistedRecord, payload: .session(.started)
        )
        var registry = AgentObservationReducer.reduce(discovery, in: AgentPresenceIndex()).registry
        let batches = hookFirst ? [hookStart, transcriptStart] : [transcriptStart, hookStart]
        for batch in batches {
            for observation in batch {
                registry = AgentObservationReducer.reduce(observation, in: registry).registry
            }
            // Also insert a liveness scan between the two sources, covering the window where a hook arriving first is misjudged.
            let reduction = LivenessReducer.reduce(
                SessionLivenessEvent(
                    sessionID: sessionID,
                    liveness: .alive(
                        AgentProcessIdentity(
                            pid: 4539,
                            launchTime: Date(timeIntervalSince1970: 1_790_564_193.027694),
                            kind: .cliWindow),
                        reliability: .bestEffort),
                    checkedAt: actualStart.addingTimeInterval(4)
                ),
                in: registry
            )
            #expect(reduction.effects.isEmpty)
            registry = reduction.registry
            #expect(registry.presentPresences[sessionID]?.status == .working)
        }

        // Same-second tool start, end and main-turn completion still take effect separately; the tolerance does not take part in event dedup or terminal-state judgment.
        for event in ["PreToolUse", "PostToolUse", "Stop"] {
            for observation in try hook("""
            {"hook_event_name":"\(event)","session_id":"same-second",\
            "prompt_id":"turn","tool_name":"Bash","tool_use_id":"tool",\
            "tool_input":{"command":"echo ok"},"last_assistant_message":"done"}
            """) {
                let reduction = AgentObservationReducer.reduce(observation, in: registry)
                #expect(reduction.disposition == .applied)
                registry = reduction.registry
            }
        }
        #expect(registry.presentPresences[sessionID]?.status == .completed)
    }
}
