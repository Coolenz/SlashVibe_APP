import CoreAudio
import Foundation

public struct SlashVibeUACAudioDeviceDescriptor: Sendable, Equatable, Identifiable {
    public let uid: String
    public let name: String
    public let manufacturer: String?
    public let transportType: UInt32
    public let modelUID: String?
    public let vendorID: UInt16?
    public let productID: UInt16?
    public let productName: String?
    public let physicalUSBRegistryID: UInt64?

    public var id: String { uid }

    public init(
        uid: String,
        name: String,
        manufacturer: String? = nil,
        transportType: UInt32 = 0,
        modelUID: String? = nil,
        vendorID: UInt16? = nil,
        productID: UInt16? = nil,
        productName: String? = nil,
        physicalUSBRegistryID: UInt64? = nil
    ) {
        self.uid = uid
        self.name = name
        self.manufacturer = manufacturer
        self.transportType = transportType
        self.modelUID = modelUID
        self.vendorID = vendorID
        self.productID = productID
        self.productName = productName
        self.physicalUSBRegistryID = physicalUSBRegistryID
    }

    public var isSlashVibeUAC: Bool {
        let haystack = [name, manufacturer, modelUID, productName]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        let productIdentityMatches =
            vendorID == SlashVibeUACDeviceCatalog.slashVibeVendorID &&
            productID == SlashVibeUACDeviceCatalog.slashVibeScreenProductID
        return transportType == kAudioDeviceTransportTypeUSB &&
            haystack.contains("slashvibe") && productIdentityMatches
    }
}
