import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Out-of-order parallel PermissionRequest (design/reduction.md "Requests").
///
/// Invariants:
/// 1. No whole-frame rejection: under any arrival order, the approval frame delivers an observation;
/// 2. `unbound:` identity delivery: an approval whose PreToolUse has not arrived keeps the unbound key, and the writeBack capability is kept;
/// 3. Content-matched binding: binding matches on (toolName, operation content); under reordering it must not cross-bind in FIFO order.
///
/// Background: a deadlock was observed in Codex.app with parallel git fetch.
/// For binder unit semantics see
/// `HookToolPermissionBinderTests`; this scenario adds the end-to-end path of real captured frames through the adapter.
/// Only this test catches regressions in the adapter output shape (activityKey, operation, capability).
///
/// Registered providers: Codex (Bash command pair), Claude (Write file pair, same tool name with different
/// `file_path` summaries). The fixtures are synthesized by aligning real captured frames to the same turn
/// (`fixtures/conformance/<provider>/t1-parallel-permissions.*`); real same-turn
/// parallel capture is still to be collected.
@Suite struct T1ParallelPermissionRequestTests {

    private static let scenario = "t1-parallel-permissions"

    /// Arrival order (fixture frame order: 0=Pre(A) 1=Pre(B) 2=Permission(A) 3=Permission(B))
    enum ArrivalOrder {
        case baseline // original captured order: each Pre precedes its Permission
        case permissionsFirst // approvals before all Pre: worst case of cross-connection reordering
        case permuted // Pre, Pre, Permission(B), Permission(A): FIFO would cross-bind
        case reversed

        func indices(for frames: [ConformanceHarness.Frame]) -> [Int] {
            let all = Array(frames.indices)
            switch self {
            case .baseline:
                return all
            case .permissionsFirst:
                return all.filter { frames[$0].isPermissionRequest }
                    + all.filter { !frames[$0].isPermissionRequest }
            case .permuted:
                return [0, 1, 3, 2]
            case .reversed:
                return all.reversed()
            }
        }
    }

    @Test(arguments: ConformanceHarness.hookScenarioAgents)
    func baselineOrderBindsEachPermissionToItsContentMatchingTool(product: AgentProduct) throws {
        let result = try replayed(order: .baseline, product: product)

        #expect(result.rejections.isEmpty)
        assertApprovalsBoundByContent(result)
    }

    @Test(arguments: ConformanceHarness.hookScenarioAgents)
    func permissionsArrivingBeforePreToolsStayUnboundAndApprovable(product: AgentProduct) throws {
        let result = try replayed(order: .permissionsFirst, product: product)

        #expect(result.rejections.isEmpty)
        let approvals = ConformanceHarness.approvalRequests(in: result)
        #expect(approvals.count == 2)
        for approval in approvals {
            // Pre has not yet arrived on another connection: the unbound identity is delivered as usual, and the writeback capability comes from blocking itself.
            #expect(approval.requestKey.hasPrefix(HookToolPermissionBinder.unboundPrefix))
            #expect(approval.capability == .writeBack)
        }
    }

    @Test(arguments: ConformanceHarness.hookScenarioAgents)
    func permutedArrivalBindsByContentNotFIFO(product: AgentProduct) throws {
        // B's approval arrives first: pure FIFO would mis-bind it to A's tool_use_id (root cause of the deadlock).
        let result = try replayed(order: .permuted, product: product)

        #expect(result.rejections.isEmpty)
        assertApprovalsBoundByContent(result)
    }

    @Test(arguments: ConformanceHarness.hookScenarioAgents)
    func reversedArrivalNeverRejectsAnyFrame(product: AgentProduct) throws {
        let result = try replayed(order: .reversed, product: product)

        #expect(result.rejections.isEmpty)
        #expect(result.deliveries.count == 4)
    }

    // MARK: - Helpers

    private func replayed(
        order: ArrivalOrder,
        product: AgentProduct
    ) throws -> ConformanceHarness.ReplayResult {
        let binding = try #require(ConformanceHarness.binding(product))
        let frames = try ConformanceHarness.frames(for: product, scenario: Self.scenario)
        return ConformanceHarness.replay(
            frames: frames,
            order: order.indices(for: frames),
            adapter: binding.adapter
        )
    }

    /// Each approval must bind to the activityKey of the PreToolUse with the same content (not unbound), and writeBack is kept.
    private func assertApprovalsBoundByContent(_ result: ConformanceHarness.ReplayResult) {
        let approvals = ConformanceHarness.approvalRequests(in: result)
        let tools = ConformanceHarness.startedTools(in: result)
        #expect(approvals.count == 2)
        #expect(tools.count == 2)

        for approval in approvals {
            guard let identity = ConformanceHarness.contentIdentity(of: approval.operation) else {
                Issue.record("expected content-bearing operation, got \(approval.operation)")
                continue
            }
            let expectedKeys = tools.filter { $0.identity == identity }.map(\.activityKey)
            #expect(expectedKeys.count == 1)
            #expect(approval.requestKey == expectedKeys.first)
            #expect(!approval.requestKey.hasPrefix(HookToolPermissionBinder.unboundPrefix))
            #expect(approval.capability == .writeBack)
        }
    }
}
