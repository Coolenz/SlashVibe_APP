import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Borrows the existing CDC owner; never opens a competing serial descriptor.
public enum ScreenTXUSBDiagnostics {
    public enum QueryError: Error, Sendable, LocalizedError {
        case timeout
        case disconnected(String)

        public var errorDescription: String? {
            switch self {
            case .timeout: "P4 did not return TX USB diagnostics before the deadline."
            case .disconnected(let reason): "P4 disconnected during TX USB diagnostics: \(reason)"
            }
        }
    }

    public static func query(
        provider: any FirmwareMaintenanceSessionStarter,
        settleNanoseconds: UInt64 = 3_000_000_000,
        timeoutNanoseconds: UInt64 = 8_000_000_000
    ) async throws -> [String] {
        let session = try await provider.acquireFirmwareUpdateSession()
        do {
            let result = try await withThrowingTaskGroup(of: [String].self) { group in
                group.addTask {
                    var lines: [String] = []
                    for await event in session.events {
                        switch event {
                        case .line(let line) where line.hasPrefix("SVDBG:TXUSB"):
                            lines.append(line)
                            if line.hasPrefix("SVDBG:TXUSB TEST ") || line.contains("start=0") {
                                return lines
                            }
                        case .disconnected(let reason):
                            throw QueryError.disconnected(reason)
                        default: break
                        }
                    }
                    throw QueryError.disconnected("CDC event stream ended")
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: timeoutNanoseconds)
                    throw QueryError.timeout
                }
                defer { group.cancelAll() }
                // STATUS starts P4's lazy host. Allow enumeration and handshake before TEST.
                try await session.send(debugCommand: "SVDBG:TXUSB STATUS")
                try await Task.sleep(nanoseconds: settleNanoseconds)
                try await session.send(debugCommand: "SVDBG:TXUSB STATUS")
                try await session.send(debugCommand: "SVDBG:TXUSB TEST")
                return try await group.next()!
            }
            await session.release()
            return result
        } catch {
            await session.release()
            throw error
        }
    }
}
