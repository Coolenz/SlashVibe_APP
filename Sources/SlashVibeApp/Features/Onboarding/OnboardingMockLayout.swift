import Foundation

/// Shared point sizes inside the fixed 1280×800 teaching canvas. Software pages
/// reserve the same heading, guidance, window and footer bands across all states.
enum OnboardingMockLayout {
    static let sectionSpacing: CGFloat = 8
    static let guidanceHeight: CGFloat = 128
    static let hintRowHeight: CGFloat = 28
    static let hintSpacing: CGFloat = 4
    static let promptHeight: CGFloat = 32
    static let windowHeight: CGFloat = 216
    static let footerHeight: CGFloat = 32
    // The examples need less guidance than the three-button voice lesson.
    // Reuse that space above the window while preserving its bottom edge.
    static let scenarioGuidanceHeight: CGFloat = 64
    static let scenarioWindowHeight = windowHeight + guidanceHeight - scenarioGuidanceHeight
}
