import CoreAudio
import Foundation
import SlashVibeDeviceProtocols
import IOKit

/// Adds SlashVibe USB identity to the shared CoreAudio inventory.
public enum SlashVibeUACDeviceCatalog {
    public static let slashVibeVendorID: UInt16 = 0x303A
    public static let slashVibeScreenProductID: UInt16 = 0x40A2

    public static func availableInputDevices() -> [SlashVibeUACAudioDeviceDescriptor] {
        describing(AudioInputDeviceCatalog.availableInputDevices())
    }

    /// Device with an output stream. V6's microphone and speaker are the input stream and output stream of the same CoreAudio device,
    /// so the output device's description has the same shape as the input device's.
    public static func availableOutputDevices() -> [SlashVibeUACAudioDeviceDescriptor] {
        describing(AudioInputDeviceCatalog.availableOutputDevices())
    }

    private static func describing(
        _ devices: [AudioInputDeviceDescriptor]
    ) -> [SlashVibeUACAudioDeviceDescriptor] {
        let identities = attachedUSBDeviceIdentities()
        return devices.compactMap { device in
            guard let deviceID = AudioInputDeviceCatalog.deviceID(forUID: device.uid) else { return nil }
            let described = SlashVibeUACAudioDeviceDescriptor(
                uid: device.uid,
                name: device.name,
                manufacturer: manufacturer(for: deviceID),
                transportType: transportType(for: deviceID),
                modelUID: modelUID(for: deviceID)
            )
            return attachingUSBIdentity(to: described, identities: identities)
        }
    }

    static func attachingUSBIdentity(
        to device: SlashVibeUACAudioDeviceDescriptor,
        identities: [USBDeviceIdentity]
    ) -> SlashVibeUACAudioDeviceDescriptor {
        let physical = matchingPhysicalUSBDevice(for: device, identities: identities)
        guard let identity = physical ?? matchingUSBIdentity(
            audioName: device.name,
            audioManufacturer: device.manufacturer,
            identities: identities
        ) else { return device }
        return withUSBIdentity(device, identity: identity, registryID: physical?.registryEntryID)
    }

    private static func withUSBIdentity(
        _ device: SlashVibeUACAudioDeviceDescriptor, identity: USBDeviceIdentity, registryID: UInt64?
    ) -> SlashVibeUACAudioDeviceDescriptor {
        return SlashVibeUACAudioDeviceDescriptor(
            uid: device.uid,
            name: device.name,
            manufacturer: device.manufacturer,
            transportType: device.transportType,
            modelUID: device.modelUID,
            vendorID: identity.vendorID,
            productID: identity.productID,
            productName: identity.productName,
            physicalUSBRegistryID: registryID
        )
    }

    public static func slashVibeUACDevice(preferredUID: String? = nil) -> SlashVibeUACAudioDeviceDescriptor? {
        matchingSlashVibeUAC(preferredUID: preferredUID, in: availableInputDevices())
    }

    /// The SlashVibe device with an output stream for plugin speaker PCM.
    public static func slashVibeSpeakerDevice(
        preferredUSBRegistryID: UInt64? = nil
    ) -> SlashVibeUACAudioDeviceDescriptor? {
        let devices = availableOutputDevices().filter(\.isSlashVibeUAC)
        guard let preferredUSBRegistryID else { return devices.first }
        let matching = devices.filter { $0.physicalUSBRegistryID == preferredUSBRegistryID }
        if matching.count == 1 { return matching[0] }

        // With exactly one Screen USB device and one unresolved Screen output, the pairing is unambiguous even if the Audio UID omits its serial.
        guard devices.count == 1, let output = devices.first, output.physicalUSBRegistryID == nil,
              output.transportType == kAudioDeviceTransportTypeUSB else { return nil }
        let attachedScreens = attachedUSBDeviceIdentities().filter {
            $0.vendorID == slashVibeVendorID && $0.productID == slashVibeScreenProductID
        }
        guard attachedScreens.count == 1, let screen = attachedScreens.first,
              screen.registryEntryID == preferredUSBRegistryID else { return nil }
        return withUSBIdentity(output, identity: screen, registryID: preferredUSBRegistryID)
    }

    /// A CoreAudio UID identifies the current OS instance, not the physical USB
    /// product forever. Prefer it when present, then recover after re-enumeration
    /// using the bounded USB + SlashVibe product identity predicate.
    public static func matchingSlashVibeUAC(
        preferredUID: String? = nil,
        in devices: [SlashVibeUACAudioDeviceDescriptor]
    ) -> SlashVibeUACAudioDeviceDescriptor? {
        if let preferredUID,
           let exactMatch = devices.first(where: { $0.uid == preferredUID && $0.isSlashVibeUAC }) {
            return exactMatch
        }
        return devices.first(where: { $0.isSlashVibeUAC })
    }

    struct USBDeviceIdentity {
        let vendorID: UInt16
        let productID: UInt16
        let productName: String?
        let manufacturer: String?
        var serialNumber: String? = nil
        var registryEntryID: UInt64? = nil
    }

    private static func matchingPhysicalUSBDevice(
        for device: SlashVibeUACAudioDeviceDescriptor,
        identities: [USBDeviceIdentity]
    ) -> USBDeviceIdentity? {
        guard device.transportType == kAudioDeviceTransportTypeUSB else { return nil }
        // The AppleUSBAudioEngine UID contains the device descriptor’s vendor, product, and serial number.
        let parts = device.uid.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "AppleUSBAudioEngine", !parts[3].isEmpty else { return nil }
        let matching = identities.filter {
            $0.vendorID == slashVibeVendorID && $0.productID == slashVibeScreenProductID &&
                $0.serialNumber?.caseInsensitiveCompare(String(parts[3])) == .orderedSame
        }
        guard matching.count == 1, let identity = matching.first,
              identity.manufacturer == String(parts[1]), identity.productName == String(parts[2]) else { return nil }
        return identity
    }

    private static func matchingUSBIdentity(
        audioName: String,
        audioManufacturer: String?,
        identities: [USBDeviceIdentity]
    ) -> USBDeviceIdentity? {
        let audioIdentity = [audioName, audioManufacturer]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        guard audioIdentity.contains("slashvibe") else { return nil }

        return identities.first {
            guard $0.vendorID == slashVibeVendorID,
                  $0.productID == slashVibeScreenProductID else { return false }
            let usbIdentity = [$0.productName, $0.manufacturer]
                .compactMap { $0 }
                .joined(separator: " ")
                .lowercased()
            return usbIdentity.contains("slashvibe")
        }
    }

    private static func attachedUSBDeviceIdentities() -> [USBDeviceIdentity] {
        guard let matching = IOServiceMatching("IOUSBHostDevice") else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var identities: [USBDeviceIdentity] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard let vendorID = registryNumber(service, key: "idVendor"),
                  let productID = registryNumber(service, key: "idProduct") else { continue }
            var registryID: UInt64 = 0
            let hasRegistryID = IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS
            identities.append(USBDeviceIdentity(
                vendorID: vendorID.uint16Value,
                productID: productID.uint16Value,
                productName: registryString(service, key: "USB Product Name"),
                manufacturer: registryString(service, key: "USB Vendor Name"),
                serialNumber: registryString(service, key: "USB Serial Number"),
                registryEntryID: hasRegistryID && registryID != 0 ? registryID : nil
            ))
        }
        return identities
    }

    private static func registryNumber(_ service: io_registry_entry_t, key: String) -> NSNumber? {
        IORegistryEntryCreateCFProperty(
            service,
            key as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? NSNumber
    }

    private static func registryString(_ service: io_registry_entry_t, key: String) -> String? {
        IORegistryEntryCreateCFProperty(
            service,
            key as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? String
    }

    private static func manufacturer(for deviceID: AudioDeviceID) -> String? {
        readStringProperty(
            objectID: deviceID,
            selector: kAudioObjectPropertyManufacturer,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }

    private static func modelUID(for deviceID: AudioDeviceID) -> String? {
        readStringProperty(
            objectID: deviceID,
            selector: kAudioDevicePropertyModelUID,
            scope: kAudioObjectPropertyScopeGlobal
        )
    }

    private static func transportType(for deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &dataSize,
            &value
        )
        return status == noErr ? value : 0
    }

    private static func readStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )

        var unmanagedValue: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(
            objectID,
            &address,
            0,
            nil,
            &dataSize,
            &unmanagedValue
        )

        guard status == noErr, let cfString = unmanagedValue?.takeRetainedValue() else {
            return nil
        }

        return cfString as String
    }
}
