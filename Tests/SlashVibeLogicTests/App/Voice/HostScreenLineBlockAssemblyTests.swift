import CoreGraphics
import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// HostScreenLineBlockAssembly block-assembly funnel (scene-routing.md "Window freezing and OCR"):
/// fragment coarse filter → row/column clustering into blocks → per-block crop re-read → block/line-level filter → line-start cleanup.
/// Coordinate convention: Vision bbox is normalized with origin at bottom-left; tests use a 1000×1000 image, 1 normalized unit = 1000px.
@Suite
struct HostScreenLineBlockAssemblyTests {
    struct Row: Sendable {
        let firstText: String
        let firstX: CGFloat
        let firstYTop: CGFloat
        let secondText: String
        let secondX: CGFloat
        let secondYTop: CGFloat
        let expected: [String]
    }

    private let imageSize = CGSize(width: 1000, height: 1000)

    private func frag(
        _ text: String,
        x: CGFloat,
        yTop: CGFloat,
        w: CGFloat = 0.06,
        h: CGFloat = 0.03,
        conf: Float = 0.9
    ) -> HostScreenLineFragment {
        // Convert yTop (ratio from top) to the bbox minY with origin at bottom-left.
        HostScreenLineFragment(text: text, bbox: CGRect(x: x, y: 1 - yTop - h, width: w, height: h), confidence: conf)
    }

    private func assemble(
        _ fragments: [HostScreenLineFragment],
        reread: @escaping (CGRect) -> [HostScreenLineFragment] = { _ in [] }
    ) -> [String] {
        HostScreenLineBlockAssembly.assembleAnnotatedBlocks(fragments: fragments, imageSize: imageSize, reread: reread)
            .map(\.text)
    }

    /// Clustering matrix: a wide horizontal gap on the same visual line (> max(30, 1.6× line height)) splits columns into independent blocks, sorted left → right within the line;
    /// lines adjacent vertically and overlapping horizontally cluster into one block, joined with \n inside the block.
    @Test(arguments: [
        Row(firstText: "\u{6B63}\u{6587}", firstX: 0.20, firstYTop: 0.10,
            secondText: "\u{83DC}\u{5355}", secondX: 0.05, secondYTop: 0.10,
            expected: ["\u{83DC}\u{5355}", "\u{6B63}\u{6587}"]),
        Row(firstText: "\u{6587}\u{4EF6}", firstX: 0.10, firstYTop: 0.10,
            secondText: "\u{8DEF}\u{5F84}", secondX: 0.10, secondYTop: 0.15,
            expected: ["\u{6587}\u{4EF6}\n\u{8DEF}\u{5F84}"]),
    ])
    func clustersFragmentsIntoBlocks(_ row: Row) {
        let lines = assemble([
            frag(row.firstText, x: row.firstX, yTop: row.firstYTop),
            frag(row.secondText, x: row.secondX, yTop: row.secondYTop),
        ])
        #expect(lines == row.expected)
    }

    /// Fragment coarse filter: height <6px, confidence <0.1, content <2 characters (icon misread).
    @Test
    func fragmentGatesDropSmallLowConfidenceAndIconMisreads() {
        let lines = assemble([
            frag("\u{6B63}\u{6587}\u{6B63}\u{5E38}", x: 0.10, yTop: 0.10),
            frag("Z", x: 0.10, yTop: 0.30, h: 0.005),        // 5px
            frag("\u{6B63}\u{6587}", x: 0.30, yTop: 0.10, conf: 0.05),    // low confidence
            frag("+", x: 0.50, yTop: 0.10),                   // content < 2 characters
        ])
        #expect(lines == ["\u{6B63}\u{6587}\u{6B63}\u{5E38}"])  // Chinese: ["body text, normal"]
    }

    /// Measured quantization levels 0.4/0.5 (the 0.5 level is mostly correct mixed layout and sidebar lines) must pass; only <0.4 is rejected.
    @Test
    func rereadQualityGateAcceptsImprovement() {
        for confidence: Float in [0.4, 0.5, 0.95] {
            let lines = HostScreenLineBlockAssembly.assembleAnnotatedBlocks(
                fragments: [frag("\u{9519}\u{8BEF}\u{9996}\u{904D}\u{6587}\u{5B57}", x: 0.10, yTop: 0.10, w: 0.30)],
                imageSize: imageSize,
                reread: { _ in [HostScreenLineFragment(text: "VoiceCaptureSession", bbox: CGRect(x: 0.05, y: 0.30, width: 0.90, height: 0.40), confidence: confidence)] }
            ).map(\.text)
            #expect(lines == ["VoiceCaptureSession"])
        }
    }

}
