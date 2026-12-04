import Foundation

/// AI scene context selection quota (AX screen context chain, scene-routing.md "AX screen context").
/// `headCharacters` / `tailCharacters` act on the **body pool** (after the sidebar is removed);
/// `historyHintCount` limits the number of history hints (the raw quota before filtering).
/// Values are calibrated for bilingual Chinese/English scenes: the same meaning in English needs 1.5–2× the characters (half-width density), and the quota takes its value from the English tail;
/// a long Chinese conversation will use up the budget (the cap is not a goal), in exchange for more context.
public struct AIContextRecipe: Sendable, Equatable {
    public let headCharacters: Int
    public let tailCharacters: Int
    public let historyHintCount: Int

    public init(headCharacters: Int, tailCharacters: Int, historyHintCount: Int) {
        self.headCharacters = headCharacters
        self.tailCharacters = tailCharacters
        self.historyHintCount = historyHintCount
    }

    /// Default quota (the same as the AI head/tail in the bundled `scene-rules.json`; the two places must have the same value —
    /// see the drift invariant in `BundledSceneRulesTests`). The AX block character cap ≈ head + tail +
    /// hints ≈ 5.9k; after merging OCR lines (measured Chinese p90 ≈ 4k, dense English up to ~12k), the server-side
    /// line budget (20000 runes) is the fallback for whole-line truncation.
    /// The 50 history hints are the raw quota **before filtering**: in fixtures the sidebar head holds navigation chrome
    /// and per-item action buttons, so filtering by geometric classification first and truncating afterwards is what lets the margin cover real task titles.
    public static let defaults = AIContextRecipe(
        headCharacters: 1600,
        tailCharacters: 3200,
        historyHintCount: 50
    )
}
