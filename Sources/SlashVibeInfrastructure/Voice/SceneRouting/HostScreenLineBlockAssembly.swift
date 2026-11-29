import CoreGraphics
import Foundation
import SlashVibeDeviceProtocols

/// A single Vision observation fragment (bbox in normalized coordinates with origin at bottom-left; confidence is the top-1 candidate confidence).
struct HostScreenLineFragment: Equatable, Sendable {
    let text: String
    let bbox: CGRect
    let confidence: Float
}

/// An OCR block produced by assembly: block text (multiple lines in a block joined by \n) + the sub-line rects within the block (top-left-origin pixel domain).
/// Sub-line rects serve only cross-source spatial dedup and DEBUG and do not go on the wire.
struct HostScreenLineAssemblyOutput: Equatable, Sendable {
    let text: String
    let lineRects: [CGRect]
}

/// Block-wise assembly after whole-frame recognition (a pure function, locked down by tests).
///
/// Coarse fragment filter → row/column clustering into blocks → per-block crop re-read (the Vision dependency is injected via `reread`) →
/// block-level/line-level filtering → line-start cleanup. Outputs one element per visual block, with multiple lines in a block joined by \n,
/// in vertical-first reading order: blocks whose left edges are roughly aligned are read top to bottom first, then it moves right.
/// All content filtering is judged on the final text after the re-read.
enum HostScreenLineBlockAssembly {
    /// Assemble blocks with line-level rects (OCR geometry is carried out of the assembly exit,
    /// for cross-source spatial dedup to consume; scene-routing.md "Cross-source dedup"). Line rect = union of the fragment bboxes in the line, aligned with the \n sub-lines in the block.
    static func assembleAnnotatedBlocks(
        fragments: [HostScreenLineFragment],
        imageSize: CGSize,
        reread: (_ cropRect: CGRect) -> [HostScreenLineFragment]
    ) -> [HostScreenLineAssemblyOutput] {
        let gated = fragments.map { pixel($0, imageSize: imageSize) }.filter { passesFragmentGates($0) }
        var blocks = clusterBlocks(of: gated)
        rereadBlocks(&blocks, imageSize: imageSize, reread: reread)
        return blocks.compactMap { annotatedBlockText($0) }
    }

    // MARK: - Pixel-domain fragments (origin top-left)

    private struct Fragment {
        let text: String
        let minX: CGFloat
        /// Top/bottom edge y with the image top as origin.
        let yTop: CGFloat
        let bottomYTop: CGFloat
        let maxX: CGFloat
        let height: CGFloat
        let confidence: Float
        var midYTop: CGFloat { (yTop + bottomYTop) / 2 }
    }

    private static func pixel(_ fragment: HostScreenLineFragment, imageSize: CGSize) -> Fragment {
        Fragment(
            text: fragment.text,
            minX: fragment.bbox.minX * imageSize.width,
            yTop: (1 - fragment.bbox.maxY) * imageSize.height,
            bottomYTop: (1 - fragment.bbox.minY) * imageSize.height,
            maxX: fragment.bbox.maxX * imageSize.width,
            height: fragment.bbox.height * imageSize.height,
            confidence: fragment.confidence
        )
    }

    // MARK: - Coarse fragment filter

    /// Height <6px | confidence <0.4 | letters/digits/Han characters <2 (icon misreads, such as "Z" or a misread Han character with a period).
    /// Confidence measured (macOS 26 + rev3) is a quantized three tiers 0.3/0.5/1.0, orthogonal to correctness: the 0.3 tier concentrates
    /// icon residue and misreads (also mixed with correct short lines), and the 0.5 tier is mostly correct mixed text and sidebar lines — the threshold must fall
    /// between the two tiers; "high-confidence misrecognition" garbage still cannot be blocked (uncalibrated).
    private static func passesFragmentGates(_ fragment: Fragment) -> Bool {
        guard fragment.height.isFinite, fragment.height >= 6 else { return false }
        guard fragment.confidence.isFinite, fragment.confidence <= 1, fragment.confidence >= 0.4 else { return false }
        return fragment.text.filter { $0.isLetter || $0.isNumber }.count >= 2
    }

    // MARK: - Row/column clustering into blocks

    private struct Block {
        var lines: [[Fragment]] = []
        var minX: CGFloat = .greatestFiniteMagnitude
        var maxX: CGFloat = 0
        var minTop: CGFloat = .greatestFiniteMagnitude
        var maxBottom: CGFloat = 0
        /// Top-left-origin bbox (pixels).
        var rect: CGRect {
            CGRect(x: minX, y: minTop, width: maxX - minX, height: maxBottom - minTop)
        }
    }

    /// Vertical-overlap row clustering (same convention as the original sortedLines): a midpoint falling within the current row's vertical span → the same row;
    /// a taller item in the row extends the span downward; within a row sort by minX left→right.
    private static func rowClusters(of fragments: [Fragment]) -> [[Fragment]] {
        let sorted = fragments.sorted { $0.midYTop < $1.midYTop }
        var rows: [[Fragment]] = []
        var currentRowMaxBottom: CGFloat?
        for fragment in sorted {
            if let rowMax = currentRowMaxBottom, fragment.midYTop < rowMax {
                rows[rows.count - 1].append(fragment)
                currentRowMaxBottom = max(rowMax, fragment.bottomYTop)
            } else {
                rows.append([fragment])
                currentRowMaxBottom = fragment.bottomYTop
            }
        }
        for index in rows.indices {
            rows[index].sort { $0.minX < $1.minX }
        }
        return rows
    }

    /// Split columns within a row by horizontal gap (> max(30, 1.6×line height)); adjacent row-columns with "horizontal overlap ≥ 0.2×narrower side
    /// and vertical gap ∈ [-3, max(12, 0.9×line height)]" merge into an open block, then are output in vertical-first reading order.
    private static func clusterBlocks(of fragments: [Fragment]) -> [Block] {
        var blocks: [Block] = []
        for row in rowClusters(of: fragments) {
            let rowHeight = row.map(\.height).sorted()[row.count / 2]
            var clusters: [[Fragment]] = []
            var current: [Fragment] = []
            for fragment in row {
                if let previous = current.last, (fragment.minX - previous.maxX) > max(30, rowHeight * 1.6) {
                    clusters.append(current)
                    current = [fragment]
                } else {
                    current.append(fragment)
                }
            }
            if !current.isEmpty { clusters.append(current) }

            for cluster in clusters {
                let clusterMinX = cluster.map(\.minX).min()!
                let clusterMaxX = cluster.map(\.maxX).max()!
                let clusterTop = cluster.map(\.yTop).min()!
                let clusterBottom = cluster.map(\.bottomYTop).max()!
                var target = -1
                var bestGap = CGFloat.greatestFiniteMagnitude
                for (index, block) in blocks.enumerated() {
                    let overlap = min(clusterMaxX, block.maxX) - max(clusterMinX, block.minX)
                    guard overlap > 0.2 * min(clusterMaxX - clusterMinX, block.maxX - block.minX) else { continue }
                    let gap = clusterTop - block.maxBottom
                    if gap >= -3, gap <= max(12, rowHeight * 0.9), gap < bestGap {
                        target = index
                        bestGap = gap
                    }
                }
                if target >= 0 {
                    blocks[target].lines.append(cluster)
                    blocks[target].minX = min(blocks[target].minX, clusterMinX)
                    blocks[target].maxX = max(blocks[target].maxX, clusterMaxX)
                    blocks[target].minTop = min(blocks[target].minTop, clusterTop)
                    blocks[target].maxBottom = max(blocks[target].maxBottom, clusterBottom)
                } else {
                    var block = Block()
                    block.lines = [cluster]
                    block.minX = clusterMinX
                    block.maxX = clusterMaxX
                    block.minTop = clusterTop
                    block.maxBottom = clusterBottom
                    blocks.append(block)
                }
            }
        }
        return verticalReadingOrder(of: blocks)
    }

    /// Taking the current leftmost block as a fixed anchor, blocks whose left-edge difference ≤ max(12px, 1.6×median glyph height) are sorted by y first,
    /// and after they are read it moves right. Tolerates small indentation/coordinate jitter, but does not widen with wide paragraphs, whole-paragraph height or later blocks.
    /// Only reorders existing paragraph blocks: whitespace between paragraphs does not trigger a column jump, nor merge a whole column into a single re-read crop box.
    private static func verticalReadingOrder(of blocks: [Block]) -> [Block] {
        var remaining = blocks.sorted { ($0.minX, $0.minTop) < ($1.minX, $1.minTop) }
        var ordered: [Block] = []
        while let anchor = remaining.first {
            let heights = anchor.lines.flatMap { $0.map(\.height) }.sorted()
            let alignmentTolerance = max(12, heights[heights.count / 2] * 1.6)
            let aligned = remaining.prefix { $0.minX - anchor.minX <= alignmentTolerance }
            ordered.append(contentsOf: aligned.sorted { ($0.minTop, $0.minX) < ($1.minTop, $1.minX) })
            remaining.removeFirst(aligned.count)
        }
        return ordered
    }

    // MARK: - Per-block crop re-read

    /// Crop box: the block bbox expanded outward (12px horizontally, 8px vertically), clamped to the image and rounded; top-left origin, can be fed directly to CGImage.cropping.
    static func cropRect(around blockRect: CGRect, in imageSize: CGSize) -> CGRect {
        let x = max(0, blockRect.minX - 12)
        let y = max(0, blockRect.minY - 8)
        let width = min(imageSize.width - x, blockRect.width + 24)
        let height = min(imageSize.height - y, blockRect.height + 16)
        return CGRect(x: x, y: y, width: width, height: height)
            .integral
            .intersection(CGRect(origin: .zero, size: imageSize))
    }

    /// Per-block crop re-read: crop the block at original size and recognize again; observations whose centers fall inside the block (expanded by 12px) and pass the quality gate
    /// (height/confidence finiteness — NaN/∞ confidence garbage must not replace a good first-pass result, enabled unconditionally)
    /// are clustered into lines and replace the block text. Re-read failure or no qualifying observation → keep the first-pass text
    /// (the re-read is an enhancement and does not drop a block because of a single block's failure).
    private static func rereadBlocks(
        _ blocks: inout [Block],
        imageSize: CGSize,
        reread: (_ cropRect: CGRect) -> [HostScreenLineFragment]
    ) {
        for index in blocks.indices {
            let blockRect = blocks[index].rect
            let crop = cropRect(around: blockRect, in: imageSize)
            let observations = reread(crop)
            guard !observations.isEmpty else { continue }
            // Convert observation boxes to the crop image's pixel domain; translate the block box to crop-image coordinates and expand by 12px for the center test.
            let cropSize = CGSize(width: crop.width, height: crop.height)
            let localBlock = CGRect(
                x: blockRect.minX - crop.minX,
                y: blockRect.minY - crop.minY,
                width: blockRect.width,
                height: blockRect.height
            )
            let kept = observations.compactMap { observation -> Fragment? in
                let fragment = pixel(observation, imageSize: cropSize)
                let center = CGPoint(x: (fragment.minX + fragment.maxX) / 2, y: fragment.midYTop)
                guard localBlock.insetBy(dx: -12, dy: -12).contains(center) else { return nil }
                guard passesFragmentGates(fragment) else { return nil }
                return fragment
            }
            guard !kept.isEmpty else { continue }
            blocks[index].lines = rowClusters(of: kept)
        }
    }

    // MARK: - Text assembly and filtering

    /// In-line joining: a horizontal gap > 0.35×glyph height adds a space (word-boundary aware).
    private static func lineText(_ line: [Fragment]) -> String {
        var text = ""
        var previous: Fragment?
        for fragment in line {
            if let prev = previous, (fragment.minX - prev.maxX) > fragment.height * 0.35 {
                text += " "
            }
            text += fragment.text
            previous = fragment
        }
        return text
    }

    /// Line-start cleanup: rule 1 (every line) strips a "symbol string + whitespace" at the line start ("• diff"→"diff", a quote mark of "suspicious" is kept);
    /// rule 2 (first line of a block only) strips an isolated single-character token + whitespace ("Q Search"→"Search", an icon-character prefix).
    static func cleanedLines(_ rawLines: [String]) -> [String] {
        rawLines.enumerated().map { index, line in
            var cleaned = stripLeadingSymbols(line)
            if index == 0 {
                cleaned = stripLeadingSingleToken(cleaned)
            }
            return cleaned
        }
    }

    static func stripLeadingSymbols(_ line: String) -> String {
        let chars = Array(line)
        guard let firstContent = chars.firstIndex(where: { $0.isLetter || $0.isNumber }),
              firstContent >= 2,
              chars[firstContent - 1].isWhitespace else { return line }
        return String(chars[firstContent...])
    }

    static func stripLeadingSingleToken(_ line: String) -> String {
        let parts = line.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0.isWhitespace })
        guard parts.count == 2, parts[0].count == 1, !parts[1].isEmpty else { return line }
        return String(parts[1])
    }

    /// Timestamps/relative times: "12:30", "5 hours", "15 min", "3m", "3m ago", "29" (Chinese unit words are matched by the pattern below).
    private static let timestampRegex = try! NSRegularExpression(
        // Chinese relative-time unit words (minute, hour, day, day, minute, week) as escapes
        pattern: "^\\d{1,2}:\\d{2}$|^\\d+\\s*(\u{5206}\u{949F}|\u{5C0F}\u{65F6}|\u{5929}|\u{65E5}|\u{5206}|\u{5468})$|^\\d+[smhdw]$|^\\d+[smhdw]\\s*ago$|^\\d+$"
    )

    static func isTimestampLike(_ text: String) -> Bool {
        timestampRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Filter + clean to produce the block's final text and retained line rects; nil = drop the whole block.
    /// Filtering is always judged on the final text after the re-read (while retaining line rects).
    private static func annotatedBlockText(_ block: Block) -> HostScreenLineAssemblyOutput? {
        let cleaned = cleanedLines(block.lines.map { lineText($0) })
        let preText = cleaned.joined(separator: "\n")
        // Block level: letters/digits/Han characters in the whole block <2 | the whole block has no letters or Han characters (pure digits + symbols such as "+99 -24")
        guard preText.filter({ $0.isLetter || $0.isNumber }).count >= 2 else { return nil }
        guard preText.contains(where: { $0.isLetter }) else { return nil }
        // Line level: when the block has body text, a single line that is "all digits/symbols" or "all a timestamp" is dropped alone and the block is kept
        let keptIndices = cleaned.indices.filter { index in
            cleaned[index].contains(where: { $0.isLetter }) && !isTimestampLike(cleaned[index])
        }
        guard !keptIndices.isEmpty else { return nil }
        let text = keptIndices.map { cleaned[$0] }.joined(separator: "\n")
        guard !isTimestampLike(text) else { return nil }
        guard !(text.contains("⌘") && text.count <= 12) else { return nil }
        return HostScreenLineAssemblyOutput(
            text: text,
            lineRects: keptIndices.map { rowRect(block.lines[$0]) }
        )
    }

    /// Line rect = union of the fragment bboxes in the line (top-left-origin pixel domain).
    private static func rowRect(_ line: [Fragment]) -> CGRect {
        let minX = line.map(\.minX).min()!
        let maxX = line.map(\.maxX).max()!
        let top = line.map(\.yTop).min()!
        let bottom = line.map(\.bottomYTop).max()!
        return CGRect(x: minX, y: top, width: maxX - minX, height: bottom - top)
    }
}
