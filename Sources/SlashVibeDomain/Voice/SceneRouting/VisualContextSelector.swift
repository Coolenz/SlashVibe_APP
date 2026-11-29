import Foundation

/// Geometry-first screen context selector (scene-routing.md "AX screen context").
///
/// After the Tier decision it takes one of two rendering paths:
/// - Tier 1 (geometry healthy): composer anchor + visual line regrouping + region classification (three classes: body/sidebar/discard);
/// - Tier 2 (geometry unavailable): tree-order fallback — StaticText document order + app-independent basic predicates + head/tail truncation.
/// Returns nil when there is no text (Tier 3, taken over by the runner's existing pure-OCR fallback).
///
/// Only four text predicates that are app-independent and deterministic are kept (placeholder / timestamp / ⌘ shortcut /
/// letterless symbols); vocabulary blacklists and role-chain judgments are never used — geometry replaces them.
public struct VisualContextSelector: Sendable {
    public init() {}

    /// Valid-rect text coverage below this value → Tier 2. Measured coverage on three Electron fixtures is 100%,
    /// leaving 20% tolerance for the odd element missing a frame.
    private static let geometryCoverageThreshold = 0.8
    /// Same-row judgment: vertical overlap with the previous fragment in the row ≥ this fraction of the smaller height.
    private static let rowOverlapRatio = 0.5
    /// Upper limit of the horizontal gap for stitching within a row (× median row height); beyond it, the fragments are split into independent same-row columns.
    private static let columnGapHeightMultiple = 3.0
    /// Word-boundary space threshold for in-row concatenation (× glyph height), at the same scope as OCR assembly.
    private static let wordGapHeightRatio = 0.35

    // MARK: - Entry

    public func render(
        fragments: [HostScreenTextFragment],
        recipe: AIContextRecipe,
        composerAnchor: ComposerAnchor?,
        windowRect: HostScreenRect?
    ) -> HostScreenTextContext? {
        let usable = fragments.filter { !$0.text.isEmpty }
        guard !usable.isEmpty else { return nil }
        let context: HostScreenTextContext?
        if let anchor = composerAnchor,
           Self.usesGeometry(fragments: usable, composerAnchor: anchor, windowRect: windowRect) {
            context = renderGeometric(usable, recipe: recipe, composerAnchor: anchor)
        } else {
            context = renderDocumentOrder(usable, recipe: recipe, composerAnchor: composerAnchor)
        }
        // Aligned with the old contract: all three segments empty = no context (nil, the same semantics as "capture failure").
        return (context?.isEmpty == false) ? context : nil
    }

    /// Tier decision (one conclusion per capture). Public so that the capture side can log which tier it belongs to.
    public static func usesGeometry(
        fragments: [HostScreenTextFragment],
        composerAnchor: ComposerAnchor?,
        windowRect: HostScreenRect?
    ) -> Bool {
        guard let anchorRect = composerAnchor?.rect,
              isValidRect(anchorRect, windowRect: windowRect) else { return false }
        let total = fragments.reduce(0) { $0 + $1.text.count }
        guard total > 0 else { return false }
        let covered = fragments
            .filter { isValidRect($0.rect, windowRect: windowRect) }
            .reduce(0) { $0 + $1.text.count }
        return Double(covered) / Double(total) >= geometryCoverageThreshold
    }

    /// Valid rect: positive width and height, and not equal to the window frame (a whole-window frame is the degenerate form where "all coordinates are the window").
    static func isValidRect(_ rect: HostScreenRect?, windowRect: HostScreenRect?) -> Bool {
        guard let rect, rect.width > 0, rect.height > 0 else { return false }
        if let windowRect, rect == windowRect { return false }
        return true
    }

    // MARK: - Tier 1: geometry rendering

    private func renderGeometric(
        _ fragments: [HostScreenTextFragment],
        recipe: AIContextRecipe,
        composerAnchor: ComposerAnchor
    ) -> HostScreenTextContext? {
        // usesGeometry already guarantees the anchor rectangle is valid; this guard only blocks direct misuse.
        guard let anchor = composerAnchor.rect else { return nil }
        let placed = fragments.compactMap { fragment -> PlacedFragment? in
            // Tier 1 discards fragments without a rect: coverage ≥ 80% keeps the loss bounded, and without coordinates they cannot take part in row regrouping.
            guard let rect = fragment.rect else { return nil }
            guard fragment.text != composerAnchor.placeholder else { return nil }
            return PlacedFragment(
                text: fragment.text,
                isStatic: fragment.isStaticText,
                hasMainLandmark: fragment.hasMainLandmark,
                orderIndex: fragment.orderIndex,
                rect: rect
            )
        }
        let rows = Self.assembleRows(placed)

        var bodyRows: [AssembledRow] = []
        var sidebarRows: [AssembledRow] = []
        for row in rows {
            if row.rect.maxY > anchor.minY { continue } // below the composer / crossing the input bar → discard
            // Body: has a main landmark (one-way strengthening), or overlaps the composer horizontally; the rest go to the sidebar hint pool.
            if row.hasMainLandmark || row.rect.horizontallyOverlaps(anchor) {
                bodyRows.append(row)
            } else {
                sidebarRows.append(row)
            }
        }

        // Body pool: take only the StaticText fragments in the row (button text is stripped when mixed in, with semantics consistent with the old second cleaning),
        // visual order (assembly already primary-sorted by midY) is kept.
        let bodyEntries = bodyRows.flatMap { row in
            Self.expandToLines(text: row.staticText, rect: row.rect)
        }
        let bodyTexts = Set(bodyEntries.map(\.text))
        let (head, tail) = Self.combineHeadTail(
            bodyEntries.map(\.text),
            headCharacters: recipe.headCharacters,
            tailCharacters: recipe.tailCharacters
        )
        let headEntries = bodyEntries.prefix(head.count).map { $0 }
        let tailEntries = bodyEntries.suffix(tail.count).map { $0 }

        // Hint pool: document order, StaticText rows first and rows containing buttons as fallback; truncated by quota.
        let hintRows = sidebarRows
            .map { row in (row: row, order: row.minOrderIndex, isStatic: row.isPureStaticText) }
            .sorted {
                if $0.isStatic != $1.isStatic { return $0.isStatic }
                return $0.order < $1.order
            }
        var seenTexts = bodyTexts
        var hintEntries: [LineEntry] = []
        for entry in hintRows where hintEntries.count < recipe.historyHintCount {
            let expanded = Self.expandToLines(text: entry.row.text, rect: entry.row.rect)
            for line in expanded
            where hintEntries.count < recipe.historyHintCount {
                // Not written as `guard !seenTexts.insert(...).inserted else { continue }`:
                // that form was measured to produce wrong results under this repo's toolchain (Swift 6.3.2 / Debug)
                // (missed entries + dedup failure), and the `if` form has the same semantics and is verified correct by fixtures.
                if seenTexts.insert(line.text).inserted {
                    hintEntries.append(line)
                }
            }
        }

        let lines = head + tail + hintEntries.map(\.text)
        let rects = (headEntries + tailEntries + hintEntries).map(\.rect)
        return HostScreenTextContext(lines: lines, lineRects: rects, omitsMiddle: !tail.isEmpty)
    }

    // MARK: - Tier 2: tree-order rendering (geometry-less fallback)

    /// All StaticText fragments in document order, discarding those after the composer's document-order upper bound, cleaned with basic predicates,
    /// truncated head/tail. Behavior is equivalent to the old chain's tree order + basic cleaning for geometry-less apps; button text is not included.
    private func renderDocumentOrder(
        _ fragments: [HostScreenTextFragment],
        recipe: AIContextRecipe,
        composerAnchor: ComposerAnchor?
    ) -> HostScreenTextContext? {
        let placeholder = composerAnchor?.placeholder
        let upperBound = composerAnchor?.orderIndex ?? Int.max
        let cleaned = fragments
            .filter { $0.isStaticText && $0.orderIndex < upperBound }
            .sorted { $0.orderIndex < $1.orderIndex }
            .filter { $0.text != placeholder }
            .flatMap { Self.normalizedLines($0.text) }
            .filter { !$0.isEmpty && Self.passesBasicPredicates($0) }
        let (head, tail) = Self.combineHeadTail(
            cleaned,
            headCharacters: recipe.headCharacters,
            tailCharacters: recipe.tailCharacters
        )
        return HostScreenTextContext(lines: head + tail, lineRects: nil, omitsMiddle: !tail.isEmpty)
    }

    // MARK: - Row regrouping

    struct PlacedFragment {
        let text: String
        let isStatic: Bool
        let hasMainLandmark: Bool
        let orderIndex: Int
        let rect: HostScreenRect
    }

    struct AssembledRow {
        var fragments: [PlacedFragment]
        /// Row rectangle = union of the StaticText fragments in the row (body view); when an all-button row serves as a hint fallback, the union of all fragments.
        let rect: HostScreenRect
        var hasMainLandmark: Bool { fragments.contains { $0.hasMainLandmark } }
        var minOrderIndex: Int { fragments.map(\.orderIndex).min() ?? 0 }
        var isPureStaticText: Bool { !fragments.isEmpty && fragments.allSatisfy(\.isStatic) }
        /// StaticText sub-lines (buttons stripped); empty = the whole row has no body text.
        var staticText: String { VisualContextSelector.joinedText(of: fragments.filter(\.isStatic)) }
        var text: String { VisualContextSelector.joinedText(of: fragments) }
    }

    /// Visual row regrouping (scene-routing.md "AX screen context"): traverse by midY primary order, and a fragment whose vertical overlap with the row's last fragment meets the threshold is judged same-row;
    /// within a row sort by minX, and split into columns when the horizontal gap exceeds the limit. Multi-line fragments (with embedded newlines in the value) become their own rows and do not take part in row stitching.
    static func assembleRows(_ fragments: [PlacedFragment]) -> [AssembledRow] {
        let sorted = fragments.sorted {
            ($0.rect.midY, $0.rect.minX) < ($1.rect.midY, $1.rect.minX)
        }
        var openRows: [[PlacedFragment]] = []
        for fragment in sorted {
            if fragment.text.contains("\n") {
                openRows.append([fragment])
                continue
            }
            if var last = openRows.last, !last.contains(where: { $0.text.contains("\n") }),
               Self.isSameRow(fragment, previous: last.last!) {
                last.append(fragment)
                openRows[openRows.count - 1] = last
            } else {
                openRows.append([fragment])
            }
        }

        var rows: [AssembledRow] = []
        for members in openRows {
            let ordered = members.sorted { $0.rect.minX < $1.rect.minX }
            let medianHeight = ordered.map(\.rect.height).sorted()[ordered.count / 2]
            var column: [PlacedFragment] = []
            func appendColumn() {
                guard !column.isEmpty else { return }
                rows.append(AssembledRow(fragments: column, rect: union(of: column)))
                column = []
            }
            for fragment in ordered {
                if let previous = column.last,
                   (fragment.rect.minX - previous.rect.maxX) > columnGapHeightMultiple * medianHeight {
                    appendColumn()
                }
                column.append(fragment)
            }
            appendColumn()
        }
        return rows
    }

    /// Chained same-row judgment against the row's last fragment (steadier than the union rectangle: a union grows with tall members and would wrongly absorb the next row's short fragments).
    private static func isSameRow(_ fragment: PlacedFragment, previous: PlacedFragment) -> Bool {
        let overlap = min(fragment.rect.maxY, previous.rect.maxY)
            - max(fragment.rect.minY, previous.rect.minY)
        let minHeight = min(fragment.rect.height, previous.rect.height)
        return overlap >= rowOverlapRatio * minHeight
    }

    private static func union(of fragments: [PlacedFragment]) -> HostScreenRect {
        HostScreenRect(
            x: fragments.map { $0.rect.minX }.min()!,
            y: fragments.map { $0.rect.minY }.min()!,
            width: fragments.map { $0.rect.maxX }.max()! - fragments.map { $0.rect.minX }.min()!,
            height: fragments.map { $0.rect.maxY }.max()! - fragments.map { $0.rect.minY }.min()!
        )
    }

    /// In-row concatenation: insert one space when the horizontal gap > the word-boundary threshold (word-boundary aware, at the same scope as OCR assembly).
    private static func joinedText(of fragments: [PlacedFragment]) -> String {
        var text = ""
        var previous: PlacedFragment?
        for fragment in fragments {
            if let prev = previous,
               (fragment.rect.minX - prev.rect.maxX) > wordGapHeightRatio * fragment.rect.height {
                text += " "
            }
            text += fragment.text
            previous = fragment
        }
        return text
    }

    private struct LineEntry {
        let text: String
        let rect: HostScreenRect
    }

    /// Split row text into upload lines (multi-line fragments with embedded newlines in the value are split, and the sub-lines share the row rectangle — spatial dedup judges by region,
    /// and the same-rectangle granularity is sufficient). Basic predicates filter here.
    private static func expandToLines(text: String, rect: HostScreenRect) -> [LineEntry] {
        normalizedLines(text)
            .filter { !$0.isEmpty && passesBasicPredicates($0) }
            .map { LineEntry(text: $0, rect: rect) }
    }

    // MARK: - Basic predicates (app-independent and deterministic; scene-routing.md "AX screen context")

    static func passesBasicPredicates(_ line: String) -> Bool {
        guard line.count > 2 else { return false }
        guard !line.contains("⌘") else { return false }
        guard line.contains(where: { $0.isLetter }) else { return false }
        return !isTimestamp(line)
    }

    /// Timestamp / relative-time patterns: `HH:MM`, `Nm ago`, bare `2d`/`21h`,
    /// Chinese-language durations (hours, minutes, days, weeks) are matched via Unicode escapes. Inline regex literals, to avoid statically storing a non-Sendable `Regex`.
    private static func isTimestamp(_ text: String) -> Bool {
        text.wholeMatch(of: /^\d{1,2}:\d{2}$|^\d+[mhs] ago$|^\d+[smhdw]?$|^\d+(\u{5C0F}\u{65F6}|\u{5206}\u{949F}|\u{5929}|\u{65E5}|\u{5468})$/) != nil
    }

    /// Upload line scope: split lines (AX values may embed newlines), trim leading/trailing whitespace, drop empty lines.
    static func normalizedLines(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - head/tail truncation

    /// Line-level head/tail truncation. When total characters ≤ head+tail the whole is returned (empty tail = not truncated);
    /// when too long the front takes up to the head budget and the back up to the tail budget, and the middle is discarded. Lines are not cut.
    static func combineHeadTail(
        _ lines: [String],
        headCharacters: Int,
        tailCharacters: Int
    ) -> (head: [String], tail: [String]) {
        let total = lines.reduce(0) { $0 + $1.count }
        guard total > headCharacters + tailCharacters else { return (lines, []) }
        var head: [String] = []
        var used = 0
        for line in lines {
            guard used < headCharacters else { break }
            head.append(line)
            used += line.count + 1
        }
        var tail: [String] = []
        var tailUsed = 0
        for line in lines.dropFirst(head.count).reversed() {
            guard tailUsed < tailCharacters else { break }
            tail.append(line)
            tailUsed += line.count + 1
        }
        return (head, tail.reversed())
    }
}
