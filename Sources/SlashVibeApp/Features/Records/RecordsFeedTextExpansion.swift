import SlashVibeDomain
import SwiftUI

enum RecordsFeedTextExpansion {
    static let collapsedLineLimit = 4
    private static let measurementEpsilon: CGFloat = 0.5

    static func isTruncated(fullHeight: CGFloat, collapsedHeight: CGFloat) -> Bool {
        guard fullHeight > 0, collapsedHeight > 0 else { return false }
        return fullHeight > collapsedHeight + measurementEpsilon
    }

    static func showsControl(
        isExpanded: Bool,
        fullHeight: CGFloat,
        collapsedHeight: CGFloat
    ) -> Bool {
        isExpanded || isTruncated(fullHeight: fullHeight, collapsedHeight: collapsedHeight)
    }
}
