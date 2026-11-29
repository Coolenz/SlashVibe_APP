import Testing
@testable import SlashVibeInfrastructure

@Suite
struct AXBrowserURLReaderTests {
    @Test
    func chineseAddressBarIsFoundWithoutWalkingLargePage() {
        let nodes = [
            AXBrowserURLNode(role: "AXWindow"),
            AXBrowserURLNode(role: "AXWebArea"),
            AXBrowserURLNode(role: "AXToolbar"),
            // "\u{5730}..." is the Chinese AX description of the browser address bar ("Address and search bar").
            AXBrowserURLNode(role: "AXTextField", description: "\u{5730}\u{5740}\u{548C}\u{641C}\u{7D22}\u{680F}", value: "chatgpt.com/c/example"),
        ]
        let url = AXBrowserURLReader.find(
            in: 0, nodeBudget: 4, withinBudget: { true }, readNode: { nodes[$0] },
            readChildren: { node in
                switch node {
                case 0: return [1, 2]
                case 1: Issue.record("Must not traverse page content"); return Array(4...1000)
                case 2: return [3]
                default: return []
                }
            }
        )
        #expect(url == "https://chatgpt.com/c/example")
    }

    @Test
    func documentURLRemainsPreferred() {
        let url = AXBrowserURLReader.find(
            in: 0, nodeBudget: 4, withinBudget: { true },
            readNode: { _ in AXBrowserURLNode(role: "AXWindow", document: "https://mail.google.com/mail/u/0/") },
            readChildren: { _ in Issue.record("Document was already available"); return [] }
        )
        #expect(url == "https://mail.google.com/mail/u/0/")
    }

    @Test(arguments: [
        AXBrowserURLNode(role: "AXTextField", description: "Search", value: "chatgpt.com"),
        // "\u{5730}..." is the Chinese AX description of the browser address bar ("Address and search bar").
        AXBrowserURLNode(role: "AXTextField", description: "\u{5730}\u{5740}\u{548C}\u{641C}\u{7D22}\u{680F}", value: "find a webpage"),
        AXBrowserURLNode(role: "AXTextField", subrole: "AXURLField", value: "chrome://newtab/"),
    ])
    func doesNotTreatSearchQueriesAsWebsites(node: AXBrowserURLNode) {
        #expect(AXBrowserURLReader.find(
            in: node, nodeBudget: 1, withinBudget: { true }, readNode: { $0 }, readChildren: { _ in [] }
        ) == nil)
    }

    @Test
    func exhaustedBudgetStopsAXReads() {
        #expect(AXBrowserURLReader.find(
            in: 0, nodeBudget: 4, withinBudget: { false },
            readNode: { _ in Issue.record("Budget exhausted"); return AXBrowserURLNode(role: "AXWindow") },
            readChildren: { _ in Issue.record("Budget exhausted"); return [] }
        ) == nil)
    }
}
