import Foundation

/// Platform-independent rectangle. Domain does not import CoreGraphics;
/// Infrastructure handles `AXValue` (AXCGRect) / `CGRect` ↔ `HostScreenRect` conversion.
/// Coordinates are AX global screen coordinates, self-consistent within one capture, with no conversion to or from window/screen coordinate systems.
public struct HostScreenRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    /// Intersection area with another rectangle (0 when there is no intersection).
    public func intersectionArea(with other: HostScreenRect) -> Double {
        let overlapWidth = min(maxX, other.maxX) - max(minX, other.minX)
        let overlapHeight = min(maxY, other.maxY) - max(minY, other.minY)
        guard overlapWidth > 0, overlapHeight > 0 else { return 0 }
        return overlapWidth * overlapHeight
    }

    /// Whether a point falls inside the rectangle (boundary included).
    public func contains(_ pointX: Double, _ pointY: Double) -> Bool {
        pointX >= minX && pointX <= maxX && pointY >= minY && pointY <= maxY
    }

    /// Whether the horizontal interval intersects another rectangle's (for region classification: horizontal overlap with the composer = body column).
    public func horizontallyOverlaps(_ other: HostScreenRect) -> Bool {
        min(maxX, other.maxX) > max(minX, other.minX)
    }
}
