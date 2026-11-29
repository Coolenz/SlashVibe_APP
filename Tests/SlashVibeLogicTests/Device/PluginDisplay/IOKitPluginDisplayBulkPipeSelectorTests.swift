import IOKit.usb
import Testing
@testable import SlashVibeDeviceRuntimeCore

// Endpoint selection pin: the direction/type constants of IOUSBLib's GetPipeProperties.
// For the vendor interface (firmware 793f8dff `main/usb_descriptors.h`), OUT 0x04 / IN 0x84 have
// the same endpoint number 4, so direction is the only criterion.
@Suite
struct IOKitPluginDisplayBulkPipeSelectorTests {
    @Test func selectsBulkOutOnly() {
        #expect(IOKitPluginDisplayBulkPipeSelector.isBulkOut(
            direction: UInt8(kUSBOut), transferType: UInt8(kUSBBulk),
            endpointNumber: 4, target: 4))
        #expect(!IOKitPluginDisplayBulkPipeSelector.isBulkOut(
            direction: UInt8(kUSBIn), transferType: UInt8(kUSBBulk),
            endpointNumber: 4, target: 4))
        #expect(!IOKitPluginDisplayBulkPipeSelector.isBulkOut(
            direction: UInt8(kUSBOut), transferType: UInt8(kUSBControl),
            endpointNumber: 4, target: 4))
        #expect(!IOKitPluginDisplayBulkPipeSelector.isBulkOut(
            direction: UInt8(kUSBOut), transferType: UInt8(kUSBBulk),
            endpointNumber: 2, target: 4))
    }
}
