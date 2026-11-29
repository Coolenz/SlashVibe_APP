import Foundation

/// One TX battery reading, carrying the screen binding generation at the time of reading; after the binding changes generation it no longer reflects the current device.
public struct TXBatteryObservation: Codable, Sendable, Equatable {
    public let battery: USBTXBattery
    public let bindingGeneration: EndpointBindingGeneration

    public init(battery: USBTXBattery, bindingGeneration: EndpointBindingGeneration) {
        self.battery = battery
        self.bindingGeneration = bindingGeneration
    }
}

/// Read TX battery. Throws `ScreenDebugCommandError.unsupportedCapability` when the device's control messages have no registered read method.
public protocol TXBatterySource: Sendable {
    func readTXBattery() async throws -> TXBatteryObservation
}
