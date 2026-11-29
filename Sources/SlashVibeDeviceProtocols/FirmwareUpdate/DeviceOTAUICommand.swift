import Foundation
import SlashVibeDomain

/// The 4-byte body of `workflowDisplay` (0x70) at address 5.
/// Firmware: the `USB_OTA_BIN_TYPE_WORKFLOW_UI` branch of `usb_ota_binary_adapter.c`.
public enum DeviceOTAUICommand {
    public static let frameType: UInt8 = 0x70
    public static func payload(phase: UInt32, target: UInt8, ordinal: Int, total: Int) throws -> Data {
        guard phase <= 5, target <= 3, (0...3).contains(total), (0...total).contains(ordinal),
              target == 0 ? ordinal == 0 : ordinal > 0,
              ![2, 3].contains(phase) || target != 0 else { throw CodecError.invalidFields }
        return Data([target, UInt8(ordinal), UInt8(total), 0])
    }
    public enum CodecError: Error, Sendable { case invalidFields }
}
