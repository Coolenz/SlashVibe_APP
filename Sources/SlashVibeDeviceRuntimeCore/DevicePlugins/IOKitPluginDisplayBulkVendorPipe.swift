import Foundation
import IOKit
import IOKit.usb

/// An opened vendor bulk OUT pipe; one instance exclusively owns one USB interface and releases it after close.
/// Writes complete synchronously on the calling thread (IOUSBLib WritePipe semantics) and are serialized by the connection layer's actor.
protocol IOKitPluginDisplayBulkPipe: AnyObject, Sendable {
    func write(_ data: Data) throws
    func close()
}

/// IOUSBLib's COM UUID constants are `CFUUIDGetConstantUUIDWithBytes` macros that Swift import
/// cannot see; the bytes are copied from the SDK header IOUSBLib.h "kIOUSBInterfaceUserClientTypeID /
/// kIOUSBInterfaceInterfaceID190" and IOCFPlugIn.h "kIOCFPlugInInterfaceID".
private enum IOKitPluginDisplayBulkUUIDs {
    static var interfaceUserClientType: CFUUID {
        CFUUIDGetConstantUUIDWithBytes(
            nil,
            0x2d, 0x97, 0x86, 0xc6, 0x9e, 0xf3, 0x11, 0xd4,
            0xad, 0x51, 0x00, 0x0a, 0x27, 0x05, 0x28, 0x61)!
    }
    static var cfPlugInInterface: CFUUID {
        CFUUIDGetConstantUUIDWithBytes(
            nil,
            0xc2, 0x44, 0xe8, 0x58, 0x10, 0x9c, 0x11, 0xd4,
            0x91, 0xd4, 0x00, 0x50, 0xe4, 0xc6, 0x42, 0x6f)!
    }
    static var usbInterfaceInterface190: CFUUID {
        CFUUIDGetConstantUUIDWithBytes(
            nil,
            0x8f, 0xdb, 0x84, 0x55, 0x74, 0xa6, 0x11, 0xd6,
            0x97, 0xb1, 0x00, 0x30, 0x65, 0xd3, 0x60, 0x8e)!
    }
}

/// Endpoint selection: the direction values of IOUSBLib's GetPipeProperties are kUSBOut = 0 / kUSBIn = 1,
/// and the type value kUSBBulk = 2 (IOKit USB.h / USBSpec.h). The vendor interface's OUT 0x04 and
/// IN 0x84 endpoints both have number 4, so direction is the only criterion — matching by endpoint number would pick the IN pipe,
/// and writing to it fails with kIOReturnBadArgument.
enum IOKitPluginDisplayBulkPipeSelector {
    static func isBulkOut(
        direction: UInt8,
        transferType: UInt8,
        endpointNumber: UInt8,
        target: UInt8
    ) -> Bool {
        direction == UInt8(kUSBOut)
            && transferType == UInt8(kUSBBulk)
            && endpointNumber == target
    }
}

/// Open the vendor interface directly in user space (IOUSBHostInterface → IOUSBInterfaceInterface).
/// The vendor interface has no kernel driver claiming it and no `/dev` node; exclusivity is guaranteed by USBInterfaceOpen's
/// interface arbitration, and does not conflict with CDCTransport's serial lease.
enum IOKitPluginDisplayBulkVendorPipe {
    static func open(
        vendorID: UInt16,
        productID: UInt16,
        interfaceNumber: UInt8,
        bulkOutEndpointNumber: UInt8
    ) throws -> any IOKitPluginDisplayBulkPipe {
        guard let opened = findAndOpenInterface(
            vendorID: vendorID,
            productID: productID,
            interfaceNumber: interfaceNumber)
        else { throw PluginDisplayBulkError.deviceNotFound }
        return try OwnedPipe(
            service: opened.service,
            plugIn: opened.plugIn,
            interface: opened.interface,
            bulkOutPipeRef: findBulkOutPipe(
                interface: opened.interface,
                endpointNumber: bulkOutEndpointNumber))
    }

    /// COM handles are counted as **(a pointer to the cell holding the struct pointer): the self of a vtbl call
    /// must be passed as **; passing the dereferenced struct pointer would jump into a garbage function table (the C idiom `(*h)->Fn(h)`).
    /// The out-parameter address of IOCreatePlugInInterfaceForService must land on a **? variable —
    /// the intermediate layer of the `UnsafeMutablePointer(&cell)` form is a dangling temporary; the kernel side succeeds,
    /// the client-side handle is lost, and it ends up misreported as deviceNotFound.
    private struct OpenedInterface {
        let service: io_object_t
        let plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>
        let interface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface190>>
    }

    private static func findAndOpenInterface(
        vendorID: UInt16,
        productID: UInt16,
        interfaceNumber: UInt8
    ) -> OpenedInterface? {
        guard let matching = IOServiceMatching("IOUSBHostInterface") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { return nil }
            guard
                matches(service, vendorID: vendorID, productID: productID, interfaceNumber: interfaceNumber),
                let opened = openInterface(service: service)
            else {
                IOObjectRelease(service)
                continue
            }
            return opened
        }
    }

    private static func matches(
        _ service: io_object_t,
        vendorID: UInt16,
        productID: UInt16,
        interfaceNumber: UInt8
    ) -> Bool {
        guard let vendor = registryNumber(service, key: "idVendor")?.uint16Value,
            vendor == vendorID,
            let product = registryNumber(service, key: "idProduct")?.uint16Value,
            product == productID,
            let interface = registryNumber(service, key: "bInterfaceNumber")?.uint8Value,
            interface == interfaceNumber
        else { return false }
        return true
    }

    private static func registryNumber(_ service: io_object_t, key: String) -> NSNumber? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber
    }

    private static func openInterface(service: io_object_t) -> OpenedInterface? {
        var plugInHandle: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>? = nil
        var score: Int32 = 0
        let openResult = IOCreatePlugInInterfaceForService(
            service,
            IOKitPluginDisplayBulkUUIDs.interfaceUserClientType,
            IOKitPluginDisplayBulkUUIDs.cfPlugInInterface,
            &plugInHandle,
            &score)
        guard openResult == KERN_SUCCESS, let handle = plugInHandle,
            let plugIn = handle.pointee
        else { return nil }

        var rawInterfaceCell: UnsafeMutableRawPointer? = nil
        let interfaceUUID = CFUUIDGetUUIDBytes(IOKitPluginDisplayBulkUUIDs.usbInterfaceInterface190)
        // QueryInterface returns HRESULT, S_OK = 0.
        let queryResult = plugIn.pointee.QueryInterface(
            UnsafeMutableRawPointer(handle), interfaceUUID, &rawInterfaceCell)
        guard queryResult == 0, let rawInterface = rawInterfaceCell else {
            plugIn.pointee.Release(UnsafeMutableRawPointer(handle))
            return nil
        }
        let interface = rawInterface.assumingMemoryBound(
            to: UnsafeMutablePointer<IOUSBInterfaceInterface190>.self)
        guard interface.pointee.pointee.USBInterfaceOpen(interface) == KERN_SUCCESS else {
            plugIn.pointee.Release(UnsafeMutableRawPointer(handle))
            return nil
        }
        return OpenedInterface(service: service, plugIn: handle, interface: interface)
    }

    private static func findBulkOutPipe(
        interface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface190>>,
        endpointNumber: UInt8
    ) throws -> UInt8 {
        var pipeCount: UInt8 = 0
        guard interface.pointee.pointee.GetNumEndpoints(interface, &pipeCount) == KERN_SUCCESS else {
            throw PluginDisplayBulkError.bulkOutPipeNotFound
        }
        // IOUSBLib's pipeRef starts from 1 (0 is the default control pipe).
        for pipeRef in 1...max(pipeCount, 1) where pipeRef <= pipeCount {
            var direction: UInt8 = 0
            var number: UInt8 = 0
            var transferType: UInt8 = 0
            var maxPacketSize: UInt16 = 0
            var interval: UInt8 = 0
            guard interface.pointee.pointee.GetPipeProperties(
                interface, pipeRef, &direction, &number, &transferType, &maxPacketSize, &interval)
                == KERN_SUCCESS
            else { continue }
            if IOKitPluginDisplayBulkPipeSelector.isBulkOut(
                direction: direction, transferType: transferType,
                endpointNumber: number, target: endpointNumber)
            {
                return pipeRef
            }
        }
        throw PluginDisplayBulkError.bulkOutPipeNotFound
    }

    private final class OwnedPipe: IOKitPluginDisplayBulkPipe, @unchecked Sendable {
        private let service: io_object_t
        private let plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>
        private let interface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface190>>
        private let pipeRef: UInt8
        private var closed = false

        init(
            service: io_object_t,
            plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>,
            interface: UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface190>>,
            bulkOutPipeRef: UInt8
        ) {
            self.service = service
            self.plugIn = plugIn
            self.interface = interface
            self.pipeRef = bulkOutPipeRef
        }

        func write(_ data: Data) throws {
            guard !closed, !data.isEmpty else { return }
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let baseAddress = raw.baseAddress else { return }
                let buffer = UnsafeMutableRawPointer(mutating: baseAddress)
                let result = interface.pointee.pointee.WritePipe(
                    interface, pipeRef, buffer, UInt32(data.count))
                if result != KERN_SUCCESS {
                    throw PluginDisplayBulkError.writeFailed(result)
                }
            }
        }

        func close() {
            guard !closed else { return }
            closed = true
            interface.pointee.pointee.USBInterfaceClose(interface)
            plugIn.pointee?.pointee.Release(UnsafeMutableRawPointer(plugIn))
            IOObjectRelease(service)
        }

        deinit { close() }
    }
}
