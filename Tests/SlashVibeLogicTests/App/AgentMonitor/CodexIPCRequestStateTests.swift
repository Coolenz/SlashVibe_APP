import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

@Suite struct CodexIPCRequestStateTests {
    @Test func contiguousPatchesReconstructTheCompleteList() throws {
        var state = CodexIPCRequestState()
        let request = node(1)
        #expect(state.consume(frame(snapshot([request], revision: 1))) == .synchronized(conversationID: "c", owner: "owner", requests: [request]))
        #expect(state.consume(frame(patches([
            .object(["op": .string("add"), "path": .array([.string("requests"), .number(1)]), "value": node(2)])
        ], base: 1, revision: 2))) == .synchronized(conversationID: "c", owner: "owner", requests: [request, node(2)]))
        #expect(state.consume(frame(patches([
            .object(["op": .string("remove"), "path": .array([.string("requests"), .number(0)])])
        ], base: 2, revision: 3))) == .synchronized(conversationID: "c", owner: "owner", requests: [node(2)]))
        #expect(state.consume(frame(patches([
            .object(["op": .string("replace"), "path": .array([.string("requests")]), "value": .array([])])
        ], base: 3, revision: 4))) == .synchronized(conversationID: "c", owner: "owner", requests: []))
    }

    @Test func gapAndMalformedPatchRequireSnapshotWithoutResolvingAnything() {
        var state = CodexIPCRequestState()
        _ = state.consume(frame(snapshot([node(1)], revision: 1)))
        #expect(state.consume(frame(patches([], base: 2, revision: 3))) == .needsSnapshot(conversationID: "c"))
        #expect(state.consume(frame(patches([], base: 3, revision: 4))) == .needsSnapshot(conversationID: "c"))
        _ = state.consume(frame(snapshot([node(1)], revision: 5)))
        #expect(state.consume(frame(patches([
            .object(["op": .string("remove"), "path": .array([.string("requests"), .number(99)])])
        ], base: 5, revision: 6))) == .needsSnapshot(conversationID: "c"))
    }

    @Test func snapshotParserDoesNotTreatPatchesOrNestedToolDataAsPending() throws {
        #expect(CodexIPCSnapshotParser.parse(framePayload: frame(patches([], base: 1, revision: 2))) == nil)
        let nested: HookJSON = .object([
            "id": .number(99), "method": .string("unrelated"), "params": node(1)
        ])
        let parsed = try #require(CodexIPCSnapshotParser.parse(framePayload: frame(snapshot([nested], revision: 1))))
        #expect(parsed.pendingApprovals.isEmpty)
    }

    @Test func nativeParserPreservesTypedIdentityAndLimitsDecisionScope() throws {
        let native = frame(snapshot([node(7), node(7, stringID: true, network: true)], revision: 1))
        let parsed = try #require(CodexIPCSnapshotParser.parse(framePayload: native))
        let requests = try #require(CodexIPCApprovalParser.parse(snapshot: parsed, epoch: "epoch"))
        #expect(requests.count == 2)
        #expect(requests[0].route.requestKey != requests[1].route.requestKey)
        #expect(requests[0].responseCapability == .writeBack)
        #expect(requests[1].responseCapability == .sourceOnly)
        #expect(requests[1].prompt.operation == .tool(name: "network-access", inputSummary: "https://example.com"))
        #expect(CodexIPCSnapshotParser.requestID(from: true) == nil)
        #expect(CodexIPCSnapshotParser.requestID(from: 1.5) == nil)
    }

    /// Real-device shape (live capture): the desktop UI's reject action is cancel
    /// rather than decline, and there is also an acceptWithExecpolicyAmendment broadened-authorization item.
    /// cancel is the reject equivalent → the island card can write back (Deny sends the protocol value decline);
    /// only accept with no reject equivalent → stays read-only.
    @Test func desktopCancelDecisionEnablesWriteBackWithoutExpansionGrant() throws {
        let amendment: HookJSON = .object(["acceptWithExecpolicyAmendment":
            .object(["execpolicy_amendment": .array([.string("curl"), .string("-I")])])])
        let cancelShape = frame(snapshot([node(8, decisions: [.string("accept"), amendment, .string("cancel")])], revision: 1))
        let parsed = try #require(CodexIPCSnapshotParser.parse(framePayload: cancelShape))
        let requests = try #require(CodexIPCApprovalParser.parse(snapshot: parsed, epoch: "epoch"))
        #expect(requests[0].responseCapability == .writeBack)

        let acceptOnly = frame(snapshot([node(9, decisions: [.string("accept")])], revision: 1))
        let parsedOnly = try #require(CodexIPCSnapshotParser.parse(framePayload: acceptOnly))
        let only = try #require(CodexIPCApprovalParser.parse(snapshot: parsedOnly, epoch: "epoch"))
        #expect(only[0].responseCapability == .sourceOnly)
    }

    @Test func rolloutEscalationIsToolIntentAndDoesNotCreateApprovalCard() throws {
        let call: [String: Any] = ["type": "response_item", "payload": ["type": "function_call", "call_id": "call", "name": "exec_command",
            "arguments": "{\"cmd\":\"echo hi\",\"sandbox_permissions\":\"require_escalated\",\"justification\":\"check\"}"]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: call), as: UTF8.self)
        let parsed = CodexRolloutParser.parse(line: line,
            session: CodexRolloutSessionMeta(threadID: "c", cwd: "/tmp", transcriptPath: "/tmp/test.jsonl"),
            observedAt: Date(), currentTurnKey: "t")
        #expect(parsed.observations.contains { if case .activity(_, .tool) = $0.payload { return true }; return false })
        #expect(!parsed.observations.contains { if case .activity(_, .userInput) = $0.payload { return true }; return false })
    }

    private func node(_ id: Int, stringID: Bool = false, network: Bool = false,
                      decisions: [HookJSON]? = nil) -> HookJSON {
        var params: [String: HookJSON] = [
            "threadId": .string("c"), "turnId": .string("t"), "itemId": .string("tool"), "command": .string("echo hi")
        ]
        if network {
            params["networkApprovalContext"] = .object(["host": .string("example.com"), "protocol": .string("https")])
            params["availableDecisions"] = .array([.string("acceptForSession"), .string("decline")])
        }
        if let decisions {
            params["availableDecisions"] = .array(decisions)
        }
        return .object(["id": stringID ? .string(String(id)) : .number(Double(id)),
                        "method": .string("item/commandExecution/requestApproval"), "params": .object(params)])
    }

    private func snapshot(_ requests: [HookJSON], revision: Int) -> HookJSON {
        .object(["type": .string("snapshot"), "revision": .number(Double(revision)),
                 "conversationState": .object(["id": .string("c"), "requests": .array(requests)])])
    }

    private func patches(_ patches: [HookJSON], base: Int, revision: Int) -> HookJSON {
        .object(["type": .string("patches"), "baseRevision": .number(Double(base)),
                 "revision": .number(Double(revision)), "patches": .array(patches)])
    }

    private func frame(_ change: HookJSON, owner: String = "owner") -> Data {
        try! JSONEncoder().encode(HookJSON.object([
            "type": .string("broadcast"), "method": .string("thread-stream-state-changed"),
            "sourceClientId": .string(owner),
            "params": .object(["conversationId": .string("c"), "change": change])
        ]))
    }
}
