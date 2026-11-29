import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain

/// Geometry-based selector (scene-routing.md "AX screen context"): Tier determination, visual line reassembly, composer anchor
/// region classification, Tier 2 tree-order fallback. Candidates are built by hand and do not depend on fixture files
/// (see `AIFixtureRegressionTests` for the full fixture pipeline).
@Suite
struct VisualContextSelectorTests {
    private func fragment(
        _ text: String, role: String = "AXStaticText",
        x: Double, y: Double, w: Double = 100, h: Double = 18,
        landmarks: [AIContentLandmark] = [], order: Int
    ) -> HostScreenTextFragment {
        HostScreenTextFragment(
            text: text, role: role,
            rect: HostScreenRect(x: x, y: y, width: w, height: h),
            landmarks: landmarks, orderIndex: order
        )
    }

    private let composer = ComposerAnchor(
        placeholder: "\u{8F93}\u{5165}\u{5185}\u{5BB9}",
        orderIndex: 10,
        rect: HostScreenRect(x: 400, y: 800, width: 400, height: 40)
    )

    private let window = HostScreenRect(x: 0, y: 0, width: 1200, height: 900)

    // MARK: - Tier determination

    @Test
    func tierRequiresComposerRectAndCoverage() {
        let fragments = [
            fragment("\u{6B63}\u{6587}\u{7247}\u{6BB5}\u{4E00}", x: 400, y: 100, order: 0),
            fragment("\u{6B63}\u{6587}\u{7247}\u{6BB5}\u{4E8C}", x: 400, y: 200, order: 1),
        ]
        // composer rect missing → Tier 2.
        #expect(!VisualContextSelector.usesGeometry(
            fragments: fragments,
            composerAnchor: ComposerAnchor(placeholder: nil, orderIndex: 10),
            windowRect: window
        ))
        // Valid rect coverage 100% → Tier 1.
        #expect(VisualContextSelector.usesGeometry(
            fragments: fragments, composerAnchor: composer, windowRect: window
        ))
    }

    // MARK: - Tier 1: region classification and line reassembly

    @Test
    func bodySidebarAndBelowComposerClassification() {
        let fragments = [
            // Body: same horizontal band above the composer.
            fragment("\u{6B63}\u{6587}\u{7B2C}\u{4E00}\u{884C}", x: 420, y: 100, order: 0),
            fragment("\u{6B63}\u{6587}\u{7B2C}\u{4E8C}\u{884C}", x: 420, y: 150, order: 1),
            // Sidebar: independent column to the left of the composer → hint.
            fragment("\u{4FA7}\u{680F}\u{4EFB}\u{52A1}\u{7532}", x: 20, y: 100, w: 200, order: 2),
            // Below the composer → dropped.
            fragment("\u{8F93}\u{5165}\u{6761}\u{4E0B}\u{65B9}\u{72B6}\u{6001}", x: 420, y: 850, order: 3),
        ]
        let context = VisualContextSelector().render(
            fragments: fragments, recipe: .defaults, composerAnchor: composer, windowRect: window
        )
        #expect(context?.lines.contains("\u{6B63}\u{6587}\u{7B2C}\u{4E00}\u{884C}") == true)
        #expect(context?.lines.contains("\u{6B63}\u{6587}\u{7B2C}\u{4E8C}\u{884C}") == true)
        #expect(context?.lines.contains("\u{4FA7}\u{680F}\u{4EFB}\u{52A1}\u{7532}") == true)
        #expect(context?.lines.contains("\u{8F93}\u{5165}\u{6761}\u{4E0B}\u{65B9}\u{72B6}\u{6001}") == false)
        // Order red line: body first, hints after.
        let bodyIndex = context?.lines.firstIndex(of: "\u{6B63}\u{6587}\u{7B2C}\u{4E00}\u{884C}")
        let hintIndex = context?.lines.firstIndex(of: "\u{4FA7}\u{680F}\u{4EFB}\u{52A1}\u{7532}")
        #expect((bodyIndex ?? -1) < (hintIndex ?? -1))
        // Tier 1 outputs line-level rects.
        #expect(context?.lineRects?.count == context?.lines.count)
    }

    // MARK: - Tier 2: tree-order fallback

    // MARK: - Budget truncation (quota contract unchanged)

    @Test
    func headTailBudgetTruncatesMiddle() {
        // Tall window + low input bar: all 200 lines are above the composer, triggering the head+tail budget truncation.
        let tallWindow = HostScreenRect(x: 0, y: 0, width: 1200, height: 7000)
        let lowComposer = ComposerAnchor(
            placeholder: nil, orderIndex: Int.max,
            rect: HostScreenRect(x: 400, y: 6500, width: 400, height: 40)
        )
        var fragments: [HostScreenTextFragment] = []
        for index in 0..<200 {
            fragments.append(fragment(
                "\u{6B63}\u{6587}\u{7B2C}\(index)\u{884C}" + String(repeating: "\u{957F}", count: 24),
                x: 420, y: Double(100 + index * 30), order: index
            ))
        }
        let context = VisualContextSelector().render(
            fragments: fragments, recipe: .defaults, composerAnchor: lowComposer, windowRect: tallWindow
        )
        #expect(context?.omitsMiddle == true)
        #expect(context?.lines.first?.contains("\u{6B63}\u{6587}\u{7B2C}0\u{884C}") == true)
        #expect(context?.lines.last?.contains("\u{6B63}\u{6587}\u{7B2C}199\u{884C}") == true)
        #expect(context?.lineRects?.count == context?.lines.count)
    }
}
