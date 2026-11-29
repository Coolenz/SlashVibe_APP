import Foundation
import Testing
@testable import SlashVibeDomain

/// Geometric merge contract (scene-routing.md "Cross-source dedup"): the AX prefix + the deduplicated OCR suffix make up a single
/// `screenLines` array; an OCR line is removed when it hits any one of spatial overlap / exact whole line / whitespace-stripped substring.
@Suite
struct ScreenLinesMergingTests {
    struct Row: Sendable {
        let axLines: [String]?
        let axRects: [HostScreenRect?]?
        let ocrLines: [String]?
        let ocrRects: [[HostScreenRect?]]?
        let expected: [String]?
    }

    private func merge(
        axLines: [String]?, axRects: [HostScreenRect?]? = nil,
        ocrLines: [String]?, ocrRects: [[HostScreenRect?]]? = nil
    ) -> [String]? {
        HostScreenLineMerger.mergedScreenLines(
            axLines: axLines, axRects: axRects, ocrLines: ocrLines, ocrRects: ocrRects
        )
    }

    /// Dedup matrix: spatial overlap removed, non-overlapping regions kept, whitespace-stripped substring removed.
    @Test(arguments: [
        Row(
            axLines: ["\u{6211}\u{4F1A}\u{68C0}\u{67E5}\u{5BA2}\u{6237}\u{7AEF}\u{7684}\u{663E}\u{793A}\u{903B}\u{8F91}"],
            axRects: [HostScreenRect(x: 100, y: 100, width: 400, height: 20)],
            ocrLines: ["\u{5B8C}\u{5168}\u{4E0D}\u{540C}\u{7684} OCR \u{6587}\u{5B57}\u{4F46}\u{540C}\u{533A}\u{57DF}"],
            ocrRects: [[HostScreenRect(x: 110, y: 102, width: 380, height: 16)]],
            expected: ["\u{6211}\u{4F1A}\u{68C0}\u{67E5}\u{5BA2}\u{6237}\u{7AEF}\u{7684}\u{663E}\u{793A}\u{903B}\u{8F91}"]
        ),
        Row(
            axLines: ["AX \u{6B63}\u{6587}\u{884C}"],
            axRects: [HostScreenRect(x: 100, y: 100, width: 400, height: 20)],
            ocrLines: ["OCR \u{72EC}\u{6709}\u{884C}"],
            ocrRects: [[HostScreenRect(x: 100, y: 500, width: 400, height: 20)]],
            expected: ["AX \u{6B63}\u{6587}\u{884C}", "OCR \u{72EC}\u{6709}\u{884C}"]
        ),
        Row(
            axLines: ["\u{6211}\u{4EEC}\u{5148}\u{68C0}\u{67E5}\u{5BA2}\u{6237}\u{7AEF}\u{4E0A}\u{4E0B}\u{6587}\u{FF0C}\u{7136}\u{540E}\u{518D}\u{9A8C}\u{8BC1}\u{540E}\u{7AEF}\u{8BC6}\u{522B}\u{8D28}\u{91CF}\u{3002}"],
            axRects: nil,
            ocrLines: ["\u{6211}\u{4EEC}\u{5148}\u{68C0}\u{67E5}\u{5BA2}\u{6237}\u{7AEF}\u{4E0A}\u{4E0B}\u{6587}\u{FF0C} \u{7136}\u{540E}\u{518D}\u{9A8C}\u{8BC1}\u{540E}\u{7AEF}\u{8BC6}\u{522B}\u{8D28}\u{91CF}\u{3002}"],
            ocrRects: nil,
            expected: ["\u{6211}\u{4EEC}\u{5148}\u{68C0}\u{67E5}\u{5BA2}\u{6237}\u{7AEF}\u{4E0A}\u{4E0B}\u{6587}\u{FF0C}\u{7136}\u{540E}\u{518D}\u{9A8C}\u{8BC1}\u{540E}\u{7AEF}\u{8BC6}\u{522B}\u{8D28}\u{91CF}\u{3002}"]
        ),
    ])
    func deduplicatesOcrLinesAgainstAX(_ row: Row) {
        #expect(merge(
            axLines: row.axLines, axRects: row.axRects, ocrLines: row.ocrLines, ocrRects: row.ocrRects
        ) == row.expected)
    }
}
