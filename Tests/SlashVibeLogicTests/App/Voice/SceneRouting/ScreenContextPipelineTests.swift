import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// End-to-end geometry pipeline (`AXTextFragmentCollector` + `VisualContextSelector`, scene-routing.md
/// "AX screen context") on synthetic AX trees shaped like the windows the pipeline targets: a chat app
/// (sidebar, conversation body, composer at the bottom) and a document app (the whole document is the
/// composer). The trees are hand-written so no captured user content is needed.
@Suite
struct ScreenContextPipelineTests {
    struct Node {
        let name: String
        let role: String?
        let subrole: String?
        let value: String?
        let title: String?
        let placeholder: String?
        let frame: HostScreenRect?
        let children: [Node]

        init(_ name: String, role: String? = "AXGroup", subrole: String? = nil, value: String? = nil,
             title: String? = nil, placeholder: String? = nil, frame: HostScreenRect? = nil,
             children: [Node] = []) {
            self.name = name; self.role = role; self.subrole = subrole; self.value = value
            self.title = title; self.placeholder = placeholder; self.frame = frame; self.children = children
        }
    }

    private struct Result {
        let context: HostScreenTextContext?
        let usesGeometry: Bool
    }

    private static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> HostScreenRect {
        HostScreenRect(x: x, y: y, width: w, height: h)
    }

    private static func text(_ name: String, _ value: String, _ frame: HostScreenRect) -> Node {
        Node(name, role: "AXStaticText", value: value, frame: frame)
    }

    private static func button(_ name: String, _ title: String, _ frame: HostScreenRect) -> Node {
        Node(name, role: "AXButton", title: title, frame: frame)
    }

    private func run(window: Node, composer: String) -> Result {
        let collector = AXTextFragmentCollector<Node>(
            nodeBudget: 10_000,
            deadline: .distantFuture,
            readChildren: { $0.children },
            readAttributes: {
                AXCandidateNodeAttributes(role: $0.role, subrole: $0.subrole, value: $0.value,
                    title: $0.title, description: nil, placeholder: $0.placeholder, frame: $0.frame)
            },
            isComposerNode: { $0.name == composer }
        )
        collector.walk(window)
        let anchor = collector.composerAnchor
        return Result(
            context: VisualContextSelector().render(
                fragments: collector.fragments, recipe: .defaults,
                composerAnchor: anchor, windowRect: window.frame
            ),
            usesGeometry: VisualContextSelector.usesGeometry(
                fragments: collector.fragments, composerAnchor: anchor, windowRect: window.frame
            )
        )
    }

    private static let chatWindow = Node("window", role: "AXWindow", frame: rect(0, 0, 1200, 800), children: [
        Node("sidebar", children: [
            text("sidebar.header", "Projects", rect(16, 60, 200, 20)),
            button("sidebar.new", "New chat", rect(16, 100, 200, 24)),
            text("sidebar.task1", "billing-service", rect(16, 140, 200, 20)),
            text("sidebar.task2", "Release checklist", rect(16, 180, 200, 20)),
        ]),
        Node("body", children: [
            button("body.history", "Show 25 earlier messages", rect(600, 70, 260, 24)),
            text("body.user1", "Can you summarize the onboarding flow?", rect(700, 120, 420, 20)),
            text("body.reply1", "The onboarding flow has three steps: pair the device, grant permissions,", rect(320, 170, 800, 20)),
            text("body.reply2", "and run a first dictation. Each step can be skipped and resumed later.", rect(320, 200, 800, 20)),
            text("body.user2", "Which step needs the microphone permission?", rect(700, 260, 420, 20)),
            text("body.reply3", "The first dictation step asks for the microphone permission.", rect(320, 310, 800, 20)),
        ]),
        Node("composer", role: "AXTextArea", placeholder: "Ask for follow-up changes", frame: rect(300, 700, 850, 60)),
        text("footer.model", "Model: default", rect(300, 770, 300, 18)),
    ])

    /// Chat layout: geometry tier, the conversation lands in the body, buttons, the composer placeholder and
    /// everything below the composer stay out, sidebar titles become hints.
    @Test
    func chatLayoutRendersConversationBodyWithoutChrome() throws {
        let result = run(window: Self.chatWindow, composer: "composer")
        let context = try #require(result.context)
        #expect(result.usesGeometry)
        #expect(context.lineRects?.count == context.lines.count)

        #expect(context.lines.contains("Can you summarize the onboarding flow?"))
        #expect(context.lines.contains("The first dictation step asks for the microphone permission."))
        #expect(!context.lines.contains { $0.contains("Show 25 earlier messages") })
        #expect(!context.lines.contains { $0.contains("Ask for follow-up changes") })
        #expect(!context.lines.contains { $0.contains("Model: default") })
        #expect(context.lines.contains("billing-service"))
    }

    /// Document app: the whole document is the composer (a single AXTextArea), so its content never enters
    /// the context; only window chrome can remain.
    @Test
    func documentAppKeepsTheDocumentOutOfContext() {
        let window = Node("window", role: "AXWindow", frame: Self.rect(0, 0, 900, 700), children: [
            Self.text("title", "Meeting notes.txt", Self.rect(380, 4, 140, 18)),
            Node("document", role: "AXTextArea",
                 value: "Meeting notes: geometry first, document order as the fallback.",
                 frame: Self.rect(0, 28, 900, 672)),
        ])
        let result = run(window: window, composer: "document")
        let lines = result.context?.lines ?? []
        #expect(!lines.contains { $0.contains("geometry first") })
        #expect(lines.count <= 3)
    }
}
