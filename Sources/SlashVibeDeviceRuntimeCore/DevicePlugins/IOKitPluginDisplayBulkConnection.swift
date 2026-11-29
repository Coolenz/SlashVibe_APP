import Foundation

/// Injectable seam for opening the vendor pipe: live goes through the IOKit user-space interface; tests inject a fake.
struct IOKitPluginDisplayBulkSystemCalls: @unchecked Sendable {
    let openVendorPipe: @Sendable (
        _ vendorID: UInt16, _ productID: UInt16, _ interfaceNumber: UInt8
    ) -> Result<any IOKitPluginDisplayBulkPipe, PluginDisplayBulkError>

    static let live = IOKitPluginDisplayBulkSystemCalls { vendorID, productID, interfaceNumber in
        Result {
            try IOKitPluginDisplayBulkVendorPipe.open(
                vendorID: vendorID,
                productID: productID,
                interfaceNumber: interfaceNumber,
                bulkOutEndpointNumber: IOKitPluginDisplayBulkConnection.bulkOutEndpointNumber)
        }.mapError { $0 as! PluginDisplayBulkError }
    }
}

/// Vendor bulk connection for full-screen images. USB identity: VID 0x303A / PID 0x40A2. The vendor interface comes after the CDC and
/// UAC2 audio interfaces, interface number 5, bulk OUT endpoint 0x04; see the firmware repo `main` for the layout:
/// `components/bsp/include/bsp/usb_descriptors.h` and `src/usb_device/descriptors.c`.
/// The connection lifecycle follows the plugin display session: open is idempotent, close is terminal; writes within a session are
/// serialized by an actor, with close queued after in-flight writes.
public actor IOKitPluginDisplayBulkConnection: PluginDisplayBulkConnection {
    public static let vendorID: UInt16 = 0x303A
    public static let productID: UInt16 = 0x40A2
    public static let interfaceNumber: UInt8 = 5
    public static let bulkOutEndpointNumber: UInt8 = 4

    private let systemCalls: IOKitPluginDisplayBulkSystemCalls
    private var pipe: (any IOKitPluginDisplayBulkPipe)?
    private var closed = false

    public init() {
        self.systemCalls = .live
    }

    init(systemCalls: IOKitPluginDisplayBulkSystemCalls) {
        self.systemCalls = systemCalls
    }

    public func open() async throws {
        if closed { throw PluginDisplayBulkError.closed }
        guard pipe == nil else { return }
        pipe = try systemCalls.openVendorPipe(
            Self.vendorID, Self.productID, Self.interfaceNumber
        ).get()
    }

    public func write(_ data: Data) async throws {
        if closed { throw PluginDisplayBulkError.closed }
        guard let pipe else { throw PluginDisplayBulkError.notOpen }
        try pipe.write(data)
    }

    public func close() async {
        pipe?.close()
        pipe = nil
        closed = true
    }
}
