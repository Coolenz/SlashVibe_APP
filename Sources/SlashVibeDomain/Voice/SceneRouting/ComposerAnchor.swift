import Foundation

/// Geometric anchor of the composer (focused input box) (scene-routing.md "AX screen context").
/// `rect` is the anchor for Tier 1 region classification (body = the horizontal band above the input bar); when unavailable the selector switches to Tier 2.
/// `orderIndex` is kept as the document-order upper bound for Tier 2; `placeholder` is used to exclude text equal to the placeholder.
public struct ComposerAnchor: Sendable, Equatable {
    public let placeholder: String?
    /// Position of the composer in document order; Tier 2 takes body candidates with `orderIndex <` this value.
    public let orderIndex: Int
    /// Composer element rectangle (AX global screen coordinates); nil = no usable geometry.
    public let rect: HostScreenRect?

    public init(placeholder: String?, orderIndex: Int, rect: HostScreenRect? = nil) {
        self.placeholder = placeholder
        self.orderIndex = orderIndex
        self.rect = rect
    }
}
