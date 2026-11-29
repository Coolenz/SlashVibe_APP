import Foundation

/// Unified text fragment: the smallest output unit of AX capture (scene-routing.md "AX screen context").
/// Text source normalization: `AXStaticText` → value; `AXButton` → title ?? description.
/// A nil `rect` means the fragment has no usable geometry: it takes part in Tier judgment and string fallback,
/// but not in spatial judgment; fragments without a rect are discarded in Tier 1 geometric rendering (coverage ≥ 80% keeps the loss bounded).
public struct HostScreenTextFragment: Sendable, Equatable {
    public let text: String
    public let role: String
    public let rect: HostScreenRect?
    public let landmarks: [AIContentLandmark]
    /// Document-order index (an increasing sequence number assigned in document order when Infrastructure traverses). Source of truth for Tier 2 sorting.
    public let orderIndex: Int

    public init(
        text: String,
        role: String,
        rect: HostScreenRect? = nil,
        landmarks: [AIContentLandmark] = [],
        orderIndex: Int
    ) {
        self.text = text
        self.role = role
        self.rect = rect
        self.landmarks = landmarks
        self.orderIndex = orderIndex
    }

    /// Whether the text comes entirely from buttons (the body pool takes only StaticText lines; button text goes to the hint pool as fallback).
    public var isStaticText: Bool { role == "AXStaticText" }

    /// Whether it has a main landmark ancestor (a one-way strengthening signal for Tier 1 region classification).
    public var hasMainLandmark: Bool { landmarks.contains { $0.kind == .main } }
}
