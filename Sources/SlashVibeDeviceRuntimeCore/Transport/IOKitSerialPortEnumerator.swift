import Foundation
import IOKit

/// IOKit user-space enumeration: reads the `/dev/cu.*` paths of `IOSerialBSDClient` nodes and walks up the registry
/// parent chain to get the identity of the owning USB device. Read-only properties; no service is opened.
enum IOKitSerialPortEnumerator {
    static func candidates() -> [CDCPortCandidate] {
        guard let matching = IOServiceMatching("IOSerialBSDClient") else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [CDCPortCandidate] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            guard let path = registryString(service, key: "IOCalloutDevice") else { continue }
            guard let usbDevice = usbHostAncestor(of: service) else {
                result.append(CDCPortCandidate(path: path))
                continue
            }
            defer { IOObjectRelease(usbDevice) }
            result.append(CDCPortCandidate(
                path: path,
                vendorID: registryNumber(usbDevice, key: "idVendor")?.uint16Value,
                productID: registryNumber(usbDevice, key: "idProduct")?.uint16Value,
                productName: registryString(usbDevice, key: "USB Product Name"),
                physicalUSBRegistryID: registryEntryID(usbDevice)
            ))
        }
        return result
    }

    static func physicalUSBRegistryID(forPath path: String) -> UInt64? {
        let matching = candidates().filter { $0.path == path }
        guard matching.count == 1 else { return nil }
        return matching[0].physicalUSBRegistryID
    }

    private static func registryEntryID(_ entry: io_registry_entry_t) -> UInt64? {
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS, id != 0 else { return nil }
        return id
    }

    /// Finds the serial port’s USB device. The AppleUSBACM parent chain goes through the interface to the device.
    /// The caller releases the returned reference. Intermediate references are released during traversal.
    private static func usbHostAncestor(of service: io_registry_entry_t) -> io_registry_entry_t? {
        var child = service
        var childOwned = false
        while true {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(child, kIOServicePlane, &parent) == KERN_SUCCESS else {
                if childOwned { IOObjectRelease(child) }
                return nil
            }
            if childOwned { IOObjectRelease(child) }
            child = parent
            childOwned = true
            if isUSBHostDevice(child) { return child }
        }
    }

    private static func isUSBHostDevice(_ entry: io_registry_entry_t) -> Bool {
        guard let className = IOObjectCopyClass(entry)?.takeRetainedValue() as String? else { return false }
        return className == "IOUSBHostDevice"
    }

    private static func registryNumber(_ entry: io_registry_entry_t, key: String) -> NSNumber? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
    }

    private static func registryString(_ entry: io_registry_entry_t, key: String) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }
}
