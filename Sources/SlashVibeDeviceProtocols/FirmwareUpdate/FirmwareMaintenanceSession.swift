import Foundation

public enum FirmwareMaintenanceSessionEvent: Sendable, Equatable, Codable {
    /// A line of text the device sends at address 4.
    case line(String)
    /// The device's reply to a maintenance request at address 5.
    case result(USBMaintenanceResult)
    case connected(path: String)
    case disconnected(reason: String)
}

public protocol FirmwareMaintenanceSession: Sendable {
    var events: AsyncStream<FirmwareMaintenanceSessionEvent> { get }

    /// Send a request at address 5.
    func send(_ request: USBMaintenanceRequest) async throws
    /// Send a debug command at address 4. The frame carries no newline: the device drops debug frames containing CR, LF, or NUL.
    func send(debugCommand: String) async throws
    func release() async
}

public protocol FirmwareMaintenanceSessionStarter: Sendable {
    func acquireFirmwareUpdateSession() async throws -> any FirmwareMaintenanceSession
}
