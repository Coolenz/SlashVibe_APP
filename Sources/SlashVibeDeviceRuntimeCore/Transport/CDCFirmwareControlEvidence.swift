import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// The two parts of evidence the device inspection reads from address 2.
struct CDCFirmwareControlEvidence: Sendable {
    let ota: USBOTAInspection
    let identity: USBFirmwareIdentity
}
