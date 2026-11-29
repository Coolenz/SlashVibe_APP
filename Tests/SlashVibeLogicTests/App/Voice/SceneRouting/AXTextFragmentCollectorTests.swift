import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Geometric-version collector traversal (AXTextFragmentCollector): budget termination invariant. Synthetic tree, no real AX.
@Suite
struct AXTextFragmentCollectorTests {
    struct TestNode {
        let name: String
        let role: String?
        let subrole: String?
        let value: String?
        let title: String?
        let description: String?
        let placeholder: String?
        let frame: HostScreenRect?
        let children: [TestNode]

        init(_ name: String, role: String? = "AXGroup", subrole: String? = nil, value: String? = nil,
             title: String? = nil, description: String? = nil, placeholder: String? = nil,
             frame: HostScreenRect? = nil, children: [TestNode] = []) {
            self.name = name; self.role = role; self.subrole = subrole; self.value = value
            self.title = title; self.description = description; self.placeholder = placeholder
            self.frame = frame; self.children = children
        }
    }

    private func makeCollector(
        root: TestNode, composerPath: String = "\0",
        nodeBudget: Int = 100, deadline: Date = .distantFuture
    ) -> AXTextFragmentCollector<TestNode> {
        AXTextFragmentCollector<TestNode>(
            nodeBudget: nodeBudget, deadline: deadline,
            readChildren: { $0.children },
            readAttributes: {
                AXCandidateNodeAttributes(role: $0.role, subrole: $0.subrole, value: $0.value,
                    title: $0.title, description: $0.description,
                    placeholder: $0.placeholder, frame: $0.frame)
            },
            isComposerNode: { $0.name == composerPath }
        )
    }

    /// Both a wide tree and a self-loop tree terminate at the budget: nodes visited do not exceed the budget + one sentinel, and exhausted is marked.
    @Test
    func traversalStopsAtNodeBudget() {
        let root = TestNode("root", children: (0..<50).map {
            TestNode("n\($0)", role: "AXStaticText", value: "\u{884C}\($0)")
        })
        let collector = makeCollector(root: root, nodeBudget: 10)
        collector.walk(root)
        #expect(collector.fragments.count == 9)
        #expect(collector.exhaustedBudget)
        #expect(collector.stopReason == "node_budget")

        let cyclic = AXTextFragmentCollector<Int>(
            nodeBudget: 800, deadline: .distantFuture,
            readChildren: { [$0] },
            readAttributes: { _ in
                AXCandidateNodeAttributes(role: "AXGroup", subrole: nil, value: nil,
                    title: nil, description: nil, placeholder: nil, frame: nil)
            },
            isComposerNode: { _ in false }
        )
        cyclic.walk(0)
        #expect(cyclic.visitedNodes == 801)
        #expect(cyclic.exhaustedBudget)
        #expect(cyclic.stopReason == "node_budget")
    }
}
