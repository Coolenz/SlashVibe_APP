import AppKit
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure

@MainActor
@Suite
struct ClaudeConversationScrollTargetResolverTests {
    @MainActor
    private final class Tree {
        struct Node {
            var role = kAXGroupRole
            var classes: [String] = []
            var url: URL?
            var frame: CGRect?
            var editable = false
            var children: [AXUIElement] = []
        }

        var nodes: [pid_t: Node] = [:]
        var childrenRead: [pid_t] = []
        let windowFrame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let bodyFrame = CGRect(x: 300, y: 80, width: 650, height: 500)
        let composerFrame = CGRect(x: 320, y: 650, width: 600, height: 100)

        func add(_ node: Node) -> AXUIElement {
            let id = pid_t(900_000 + nodes.count)
            nodes[id] = node
            return AXUIElementCreateApplication(id)
        }

        func id(_ element: AXUIElement) -> pid_t {
            var pid: pid_t = 0
            precondition(AXUIElementGetPid(element, &pid) == .success)
            return pid
        }

        lazy var resolver = ClaudeConversationScrollTargetResolver(
            attribute: { [unowned self] element, key in
                let id = id(element)
                guard let node = nodes[id] else { return nil }
                switch key {
                case kAXRoleAttribute: return node.role as NSString
                case "AXDOMClassList": return node.classes as NSArray
                case kAXURLAttribute: return node.url as NSURL?
                case kAXChildrenAttribute:
                    childrenRead.append(id)
                    return node.children as NSArray
                default: return nil
                }
            }, frame: { [unowned self] in nodes[id($0)]?.frame },
            valueIsSettable: { [unowned self] in nodes[id($0)]?.editable == true })

        func window(bodyChildren: [AXUIElement] = [],
                    additionalChildren: [AXUIElement] = []) -> (window: AXUIElement, body: AXUIElement, web: AXUIElement) {
            let scroll = add(.init(classes: ["overflow-y-auto"], frame: bodyFrame, children: bodyChildren))
            let body = add(.init(classes: ["epitaxy-chat-panel-body"], frame: bodyFrame, children: [scroll]))
            let composer = add(.init(role: kAXTextAreaRole, frame: composerFrame, editable: true))
            let web = add(.init(role: "AXWebArea", url: URL(string: "https://claude.ai/epitaxy/local_gui"),
                                children: [composer, body] + additionalChildren))
            let window = add(.init(role: kAXWindowRole, frame: windowFrame, children: [web]))
            return (window, scroll, web)
        }
    }

    @Test func messageCodeEditorAndNestedScrollDoNotCompeteWithComposer() throws {
        let tree = Tree()
        let editor = tree.add(.init(role: kAXTextAreaRole, frame: tree.composerFrame, editable: true))
        let nested = tree.add(.init(classes: ["overflow-y-auto"], frame: tree.bodyFrame, children: [editor]))
        let target = tree.window(bodyChildren: [nested])
        let location = try tree.resolver.locateBody(window: target.window, windowFrame: tree.windowFrame, guiSessionID: "gui")
        #expect(location.point == CGPoint(x: 620, y: 330))
    }

    @Test func unrelatedWebAreaDoesNotConsumeTargetSessionBudget() throws {
        let tree = Tree()
        let history = (0..<2_000).map { _ in tree.add(.init()) }
        let other = tree.add(.init(role: "AXWebArea", url: URL(string: "https://claude.ai/epitaxy/local_other"), children: history))
        let target = tree.window()
        tree.nodes[tree.id(target.window)]?.children.append(other)
        let location = try tree.resolver.locateBody(window: target.window, windowFrame: tree.windowFrame, guiSessionID: "gui")
        #expect(location.context.map { CFEqual($0, target.web) } == true)
        #expect(!tree.childrenRead.contains(tree.id(other)))
    }

    @Test func wrongSessionCannotSupplyScrollTarget() {
        let tree = Tree()
        let target = tree.window()
        #expect(throws: HostConversationScrollError.targetUnavailable) {
            try tree.resolver.locateBody(window: target.window, windowFrame: tree.windowFrame, guiSessionID: "other")
        }
    }

    @Test(arguments: [false, true])
    func secondComposerOrConversationBodyStillRejectsAmbiguity(secondComposerInsteadOfSecondBody: Bool) {
        let tree = Tree()
        let target: (window: AXUIElement, body: AXUIElement, web: AXUIElement)
        if secondComposerInsteadOfSecondBody {
            let other = tree.add(.init(role: kAXTextAreaRole, frame: tree.composerFrame, editable: true))
            target = tree.window(additionalChildren: [other])
        } else {
            let scroll = tree.add(.init(classes: ["overflow-y-auto"], frame: tree.bodyFrame))
            let other = tree.add(.init(classes: ["epitaxy-chat-panel-body"], frame: tree.bodyFrame, children: [scroll]))
            target = tree.window(additionalChildren: [other])
        }
        #expect(throws: HostConversationScrollError.targetUnavailable) {
            try tree.resolver.locateBody(window: target.window, windowFrame: tree.windowFrame, guiSessionID: "gui")
        }
    }

    @Test func unrecognizedLargeTreeRetainsSearchLimit() {
        let tree = Tree()
        let children = (0..<2_000).map { _ in tree.add(.init()) }
        let target = tree.window(additionalChildren: children)
        #expect(throws: HostConversationScrollError.targetUnavailable) {
            try tree.resolver.locateBody(window: target.window, windowFrame: tree.windowFrame, guiSessionID: "gui")
        }
        #expect(tree.childrenRead.count <= 1_600)
    }
}
