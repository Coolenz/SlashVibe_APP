import Foundation

/// The device's requirement for host session scrolling, reported with changes of input state. When `direction` is not none it starts or keeps scrolling the session of
/// `target` in that direction, and when none it ends. The device does not report again while the key is held, so there is no renewal.
public struct HostScrollDirective: Sendable, Equatable, Codable {
    public let direction: USBInputReport.HostScroll
    /// Present only when `direction` is not none.
    public let target: USBInputReport.Target?

    public init(direction: USBInputReport.HostScroll, target: USBInputReport.Target?) {
        self.direction = direction
        self.target = target
    }
}
