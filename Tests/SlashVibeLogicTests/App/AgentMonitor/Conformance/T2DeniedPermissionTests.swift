import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// A permission denial has no hook-side terminal event (design/perception.md "Abort"); the card must not hang on it.
///
/// Real denial path (captured on both providers):
/// UserPromptSubmit(turnA) → PreToolUse → PermissionRequest → the user denies on the provider side
/// (no frame is produced) → directly UserPromptSubmit(turnB). A Claude Write permission denial never fires
/// PostToolUse / PostToolUseFailure, and a denied turn does not necessarily have a Stop either.
///
/// Invariants:
/// 1. Tool started does not announce approval resolved — Pre arriving first only builds an activity, and the approval stays pending after it arrives;
/// 2. Approvals do not dangle — when the next turn starts, the old main turn leaves as a whole (removeCompletion), and the pending approval disappears with it,
///    leaving no phantom request.
///
/// fixture: `fixtures/conformance/<provider>/t2-denied-permission.*`, a really captured denial path
/// of four frames (0=UPS(turnA) 1=Pre 2=Permission 3=UPS(turnB)).
@Suite struct T2DeniedPermissionTests {

    private static let scenario = "t2-denied-permission"

    @Test(arguments: ConformanceHarness.hookScenarioAgents)
    func toolStartedDoesNotResolveLaterApproval(product: AgentProduct) throws {
        let (steps, rejections) = try replayed(product: product)
        #expect(rejections.isEmpty)
        #expect(steps.count == 4)

        // Frame 1 (PreToolUse): the tool has started, no approval yet
        let afterPre = try sessionPresence(in: steps[1].registry)
        #expect(afterPre.inputInbox.pendingApprovals.isEmpty)

        // Frame 2 (PermissionRequest): approval pending, writeBack, already bound to Pre's tool_use_id —
        // if the reducer treated tool started as a resolution tombstone, this would be empty or resolved
        let afterPerm = try sessionPresence(in: steps[2].registry)
        let approvals = afterPerm.inputInbox.pendingApprovals
        #expect(approvals.count == 1)
        #expect(approvals.first?.responseCapability == .writeBack)
        #expect(approvals.first?.toolActivityKey.hasPrefix(HookToolPermissionBinder.unboundPrefix) == false)
    }

    @Test(arguments: ConformanceHarness.hookScenarioAgents)
    func nextTurnStartRetiresDeniedApprovalWithoutHang(product: AgentProduct) throws {
        let (steps, rejections) = try replayed(product: product)
        #expect(rejections.isEmpty)

        let before = try sessionPresence(in: steps[2].registry)
        let retiredTurnID = try #require(before.currentMainTurn?.id)

        // Frame 3 (next-turn UserPromptSubmit): the old main turn is removed as a whole, the pending approval does not dangle
        let final = try sessionPresence(in: steps[3].registry)
        #expect(final.inputInbox.pendingApprovals.isEmpty)
        let newTurn = try #require(final.currentMainTurn)
        #expect(newTurn.id != retiredTurnID)
        guard case .working = newTurn.state else {
            Issue.record("expected new turn working, got \(newTurn.state)")
            return
        }
        // Exit mechanism assertion: the old main turn is removed via removeCompletion, not silently dropped
        #expect(steps[3].effects.contains { effect in
            if case .removeCompletion(let turnID) = effect { return turnID == retiredTurnID }
            return false
        })
    }

    // MARK: - Helpers

    private func replayed(
        product: AgentProduct
    ) throws -> ([ConformanceHarness.ReducerStep], [HookAdapterRejection]) {
        let binding = try #require(ConformanceHarness.binding(product))
        let frames = try ConformanceHarness.frames(for: product, scenario: Self.scenario)
        let result = ConformanceHarness.replayThroughReducer(frames: frames, adapter: binding.adapter)
        return (result.steps, result.rejections)
    }

    private func sessionPresence(in registry: AgentPresenceIndex) throws -> AgentPresence {
        try #require(registry.presentPresences.values.first)
    }
}
