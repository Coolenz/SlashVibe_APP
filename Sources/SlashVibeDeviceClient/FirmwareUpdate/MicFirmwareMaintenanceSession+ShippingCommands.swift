import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

extension MicFirmwareMaintenanceSession {
    func shipping(_ command: TXShippingCommand) async throws -> TXShippingStatus {
        let before = try await shippingStatus()
        guard command != .status else { return before }
        guard !before.pending, let operation = command.operation else { throw TXShippingError.busy }
        let verb: String
        switch command {
        case .query: verb = "SHIP_QUERY"
        case .arm: verb = "SHIP_ARM"
        case .cancel: verb = "SHIP_CANCEL"
        case .status: preconditionFailure("Passive status cannot enqueue shipping commands")
        }
        let line: String
        do {
            line = try await exchangeMaintenance("SVDBG:TXUSB \(verb)", prefix: "SVDBG:TXUSB SHIP queued=", timeout: .seconds(3))
        } catch MicFirmwareTransportError.timeout {
            throw TXShippingError.timeout
        }
        guard let fields = ScreenDebugLineParser.keyValueFields(in: line),
              fields["op"] == String(operation), fields["confirmed"] == "0",
              let queued = fields["queued"], ["0", "1"].contains(queued),
              let result = fields["result"] else { throw TXShippingError.invalidResponse }
        guard queued == "1", result == "ESP_OK" else { throw TXShippingError.rejected(result) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline {
            let status = try await shippingStatus()
            guard status.operation == operation, status.generation != before.generation else {
                throw TXShippingError.invalidResponse
            }
            if !status.pending {
                if status.outcome == 4 { throw TXShippingError.timeout }
                guard status.confirmed, status.outcome == 3, status.result == 0,
                      command != .arm || status.state == 1,
                      command != .cancel || status.allowsMaintenance else {
                    throw TXShippingError.rejected("outcome=\(status.outcome) state=\(status.state) result=\(status.result)")
                }
                return status
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TXShippingError.timeout
    }

    func requireNormalShippingState() async throws {
        do {
            let status = try await shippingStatus()
            guard !status.pending, !status.guarded else { throw TXShippingError.maintenanceBlocked(status) }
        } catch TXShippingError.unsupported {
            // Only an explicit usage return from the P4 firmware means the shipping feature is unimplemented; timeouts and device rejections must block maintenance.
        }
    }

    private func shippingStatus() async throws -> TXShippingStatus {
        do {
            return try TXShippingResponseParser.parse(await exchangeMaintenance(
                "SVDBG:TXUSB SHIP_STATUS", prefix: "SVDBG:TXUSB SHIP_STATUS ", timeout: .seconds(3)))
        } catch MicFirmwareTransportError.unsupportedCapability {
            throw TXShippingError.unsupported
        } catch MicFirmwareTransportError.timeout {
            throw TXShippingError.timeout
        }
    }
}
