import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// A one-at-a-time TXUSB presence query. Replies at address 4 carry no request number and are identified
/// identifies it; a mismatched line does not settle the query, which waits for the timeout. Matching follows the same prefix rule as
/// MicFirmwareMaintenanceSession (SlashVibeDeviceClient/FirmwareUpdate/MicFirmwareMaintenanceSession.swift).
final class CDCTXUSBStatusHandler: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CDCLightQueryResponse<ControllerUSBObservation>?

    func begin() throws -> CDCLightQueryResponse<ControllerUSBObservation> {
        try lock.withLock {
            guard pending == nil else { throw ControllerUSBCheckError.unavailable("Another TXUSB status query is active.") }
            let response = CDCLightQueryResponse<ControllerUSBObservation>()
            pending = response
            return response
        }
    }

    func finish(_ response: CDCLightQueryResponse<ControllerUSBObservation>) {
        lock.withLock {
            if pending === response { pending = nil }
        }
    }

    /// On session invalidation, finish the in-flight query; the caller is responsible for asynchronously resolving the return value.
    func invalidate() -> CDCLightQueryResponse<ControllerUSBObservation>? {
        lock.withLock {
            let response = pending
            pending = nil
            return response
        }
    }

    func ingest(_ line: String) async {
        guard let response = lock.withLock({ pending }) else { return }
        guard line.hasPrefix("SVDBG:TXUSB ") else { return }
        if line.hasPrefix("SVDBG:TXUSB usage=") {
            await response.resolve(.failure(ControllerUSBCheckError.unavailable(line)))
            return
        }
        guard let fields = ScreenDebugLineParser.keyValueFields(in: line) else { return }
        if fields["start"] == "0" {
            await response.resolve(.failure(ControllerUSBCheckError.unavailable(line)))
            return
        }
        guard let state = fields["state"] else {
            await response.resolve(.failure(ControllerUSBCheckError.invalidResponse))
            return
        }
        guard let present = fields["usb_now"], ["0", "1"].contains(present),
              let enumerated = fields["enum"], ["0", "1"].contains(enumerated),
              let protocolReady = fields["protocol"], ["0", "1"].contains(protocolReady) else {
            await response.resolve(.failure(ControllerUSBCheckError.invalidResponse))
            return
        }
        await response.resolve(.success(.init(
            connected: present == "1" && enumerated == "1",
            protocolReady: state == "READY" && protocolReady == "1")))
    }
}
