import CoreGraphics

enum ContentBreakpoint: Equatable {
    case compact
    case regular
    case wide

    static func current(contentWidth: CGFloat) -> ContentBreakpoint {
        if contentWidth < Theme.Layout.contentCompactMaxWidth { return .compact }
        if contentWidth < Theme.Layout.contentRegularMaxWidth { return .regular }
        return .wide
    }

    var statCardColumns: Int {
        switch self {
        case .compact: return 1
        case .regular: return 2
        case .wide: return 3
        }
    }
}
