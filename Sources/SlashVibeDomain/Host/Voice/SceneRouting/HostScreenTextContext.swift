import Foundation

/// Screen text context produced by AX capture (scene-routing.md "AX screen context"):
/// ordered lines + line-level rectangles + middle-elision marker. The head/tail/hints
/// three-segment pool split is the selector's internal strategy and does not enter the domain contract (the server receives only a flat line array).
///
/// `lines` order = upload order: body head, body tail, sidebar hints. Guaranteed by the selector;
/// the server's `term_sources` line numbers and the Records "first k lines from AX" annotation both rely on this order.
/// `lineRects` aligns with `lines` by index and is nil in Tier 2 (tree-order rendering);
/// serves only cross-source dedup and DEBUG, and does not enter the wire.
public struct HostScreenTextContext: Sendable, Equatable {
    public let lines: [String]
    public let lineRects: [HostScreenRect?]?
    /// The body exceeded the budget and was truncated in the middle at least once.
    public let omitsMiddle: Bool

    public init(lines: [String], lineRects: [HostScreenRect?]? = nil, omitsMiddle: Bool = false) {
        self.lines = lines
        self.lineRects = lineRects
        self.omitsMiddle = omitsMiddle
    }

    /// All empty = no context (consistent with the semantics of "capture failure returns nil").
    public var isEmpty: Bool { lines.allSatisfy(\.isEmpty) }
}
