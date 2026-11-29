import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// AX node attributes (the normalized result of an AX batch read, for the collector to make pure traversal decisions).
struct AXCandidateNodeAttributes: Sendable {
    let role: String?
    let subrole: String?
    let value: String?
    let title: String?
    let description: String?
    let placeholder: String?
    let frame: HostScreenRect?
}

/// AX text fragment collector (geometry edition, scene-routing.md "AX screen context").
///
/// The node type is generic: live runs on `AXUIElement` (inside the `AXCaptureActor` isolation domain),
/// and fixture regression tests run on decoded AX tree nodes; the same traversal logic ensures fixture regression covers
/// the real code path. Only the mechanical AX → fragment conversion is done here: maintain the landmark ancestor chain, skip
/// landmark container nodes themselves, normalize the text source, and record the composer anchor (including geometry).
/// No isolation annotation: closure parameters are not Sendable, and an instance is used synchronously only within the isolation domain that created it (an actor or a test).
final class AXTextFragmentCollector<Node> {
    private let readChildren: (Node) -> [Node]?
    private let readAttributes: (Node) -> AXCandidateNodeAttributes
    private let isComposerNode: (Node) -> Bool

    private(set) var fragments: [HostScreenTextFragment] = []
    private(set) var composerAnchor: ComposerAnchor?
    private(set) var exhaustedBudget = false

    private let nodeBudget: Int
    private let deadline: Date
    private(set) var visitedNodes = 0
    private(set) var stopReason: String?
    private var landmarkStack: [AIContentLandmark] = []

    init(
        nodeBudget: Int,
        deadline: Date,
        readChildren: @escaping (Node) -> [Node]?,
        readAttributes: @escaping (Node) -> AXCandidateNodeAttributes,
        isComposerNode: @escaping (Node) -> Bool
    ) {
        self.nodeBudget = nodeBudget
        self.deadline = deadline
        self.readChildren = readChildren
        self.readAttributes = readAttributes
        self.isComposerNode = isComposerNode
    }

    private enum Visit {
        case node(Node)
        case leaveLandmark
    }

    func walk(_ root: Node) {
        // The AX tree comes from an external process and its depth is uncontrollable; an explicit work stack avoids exhausting the voice task's thread stack.
        var pending: [Visit] = [.node(root)]
        defer { landmarkStack.removeAll(keepingCapacity: true) }
        while let visit = pending.popLast() {
            switch visit {
            case .leaveLandmark:
                landmarkStack.removeLast()
            case .node(let node):
                visitedNodes += 1
                guard visitedNodes <= nodeBudget, Date() <= deadline else {
                    exhaustedBudget = true
                    stopReason = visitedNodes > nodeBudget ? "node_budget" : "deadline"
                    return
                }
                let attributes = readAttributes(node)
                if isComposerNode(node), composerAnchor == nil {
                    composerAnchor = ComposerAnchor(
                        placeholder: attributes.placeholder,
                        orderIndex: fragments.count,
                        rect: attributes.frame
                    )
                }
                if Self.isLandmark(subrole: attributes.subrole) {
                    landmarkStack.append(Self.landmark(from: attributes))
                    pending.append(.leaveLandmark)
                } else {
                    produceFragmentIfNeeded(from: attributes)
                }
                guard let children = readChildren(node) else {
                    exhaustedBudget = true
                    stopReason = "children_read_failed"
                    return
                }
                // Push in reverse order to preserve the original document order, and restore the sibling nodes' ancestor chain after leaving a container.
                pending.append(contentsOf: children.reversed().map(Visit.node))
            }
        }
    }

    /// Text source normalization: AXStaticText → value; AXButton → title ?? description.
    /// Other roles produce no fragments (to avoid description noise from AXImage/AXLink). Sidebar history buttons go through AXButton.
    private func produceFragmentIfNeeded(from attributes: AXCandidateNodeAttributes) {
        let role = attributes.role ?? ""
        let text: String?
        switch role {
        case "AXStaticText":
            text = attributes.value
        case "AXButton":
            text = attributes.title?.isEmpty == false ? attributes.title : attributes.description
        default:
            text = nil
        }
        guard let text, !text.isEmpty else { return }
        fragments.append(HostScreenTextFragment(
            text: text,
            role: role,
            rect: attributes.frame,
            landmarks: landmarkStack,
            orderIndex: fragments.count
        ))
    }

    // MARK: - landmark normalization

    private static func isLandmark(subrole: String?) -> Bool {
        subrole?.hasPrefix("AXLandmark") == true
    }

    private static func landmark(from attributes: AXCandidateNodeAttributes) -> AIContentLandmark {
        let kind: AIContentLandmark.Kind
        switch attributes.subrole ?? "" {
        case "AXLandmarkMain": kind = .main
        case "AXLandmarkNavigation": kind = .navigation
        case "AXLandmarkComplementary": kind = .complementary
        case "AXLandmarkRegion": kind = .region
        case "AXLandmarkSearch": kind = .search
        default: kind = .other
        }
        return AIContentLandmark(kind: kind, label: attributes.description)
    }
}
