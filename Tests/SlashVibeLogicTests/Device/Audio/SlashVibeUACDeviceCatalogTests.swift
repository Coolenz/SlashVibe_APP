import CoreAudio
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct SlashVibeUACDeviceCatalogTests {
    @Test
    func enrichesCoreAudioIdentityWithoutChangingCaptureUID() {
        let device = SlashVibeUACAudioDeviceDescriptor(
            uid: "core-audio-uid",
            name: "SlashVibe Microphone",
            manufacturer: "SlashVibe",
            transportType: kAudioDeviceTransportTypeUSB,
            modelUID: "SlashVibe-UAC2"
        )
        let enriched = SlashVibeUACDeviceCatalog.attachingUSBIdentity(
            to: device,
            identities: [.init(
                vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
                productID: SlashVibeUACDeviceCatalog.slashVibeScreenProductID,
                productName: "SlashVibe Screen",
                manufacturer: "SlashVibe"
            )]
        )

        #expect(!device.isSlashVibeUAC)
        #expect(enriched.isSlashVibeUAC)
        #expect(enriched.uid == device.uid)
        #expect(enriched.name == device.name)
        #expect(enriched.modelUID == device.modelUID)
        #expect(enriched.transportType == device.transportType)
    }

    @Test
    func requiresUSBTransportAndSlashVibeProductIdentity() {
        let usb = descriptor(uid: "uac", name: "SlashVibe Microphone")
        let builtIn = descriptor(
            uid: "built-in",
            name: "SlashVibe Microphone",
            transport: kAudioDeviceTransportTypeBuiltIn
        )
        let unrelatedUSB = SlashVibeUACAudioDeviceDescriptor(
            uid: "other",
            name: "Conference Microphone",
            manufacturer: "Other",
            transportType: kAudioDeviceTransportTypeUSB,
            modelUID: "Other-UAC"
        )
        let wrongProduct = SlashVibeUACAudioDeviceDescriptor(
            uid: "wrong-product",
            name: "SlashVibe Microphone",
            manufacturer: "SlashVibe",
            transportType: kAudioDeviceTransportTypeUSB,
            modelUID: "SlashVibe-UAC2",
            vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
            productID: 0xFFFF,
            productName: "SlashVibe-Board"
        )

        #expect(usb.isSlashVibeUAC)
        #expect(!builtIn.isSlashVibeUAC)
        #expect(!unrelatedUSB.isSlashVibeUAC)
        #expect(!wrongProduct.isSlashVibeUAC)

        let partialProduct = SlashVibeUACAudioDeviceDescriptor(
            uid: "partial-product",
            name: "SlashVibe Microphone",
            manufacturer: "SlashVibe",
            transportType: kAudioDeviceTransportTypeUSB,
            vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID
        )
        #expect(!partialProduct.isSlashVibeUAC)

        let unrelatedDevice = SlashVibeUACAudioDeviceDescriptor(
            uid: "conference-mic",
            name: "Conference Microphone",
            transportType: kAudioDeviceTransportTypeUSB
        )
        let enriched = SlashVibeUACDeviceCatalog.attachingUSBIdentity(
            to: unrelatedDevice,
            identities: [.init(
                vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
                productID: SlashVibeUACDeviceCatalog.slashVibeScreenProductID,
                productName: "SlashVibe Screen",
                manufacturer: "SlashVibe"
            )]
        )

        #expect(enriched == unrelatedDevice)
        #expect(!enriched.isSlashVibeUAC)

        let modelOnly = SlashVibeUACAudioDeviceDescriptor(
            uid: "uac",
            name: "USB Audio Device",
            manufacturer: nil,
            transportType: kAudioDeviceTransportTypeUSB,
            modelUID: "com.slashvibe.uac2.microphone",
            vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
            productID: SlashVibeUACDeviceCatalog.slashVibeScreenProductID
        )

        #expect(modelOnly.isSlashVibeUAC)
    }

    @Test
    func preferredUIDWinsThenControlledIdentityRecoversAfterReenumeration() {
        let first = descriptor(uid: "first", name: "SlashVibe Microphone")
        let preferred = descriptor(uid: "preferred", name: "SlashVibe UAC2")

        #expect(
            SlashVibeUACDeviceCatalog.matchingSlashVibeUAC(
                preferredUID: "preferred",
                in: [first, preferred]
            )?.uid == "preferred"
        )
        #expect(
            SlashVibeUACDeviceCatalog.matchingSlashVibeUAC(
                preferredUID: "old-enumeration-uid",
                in: [first]
            )?.uid == "first"
        )
    }

    private func descriptor(
        uid: String,
        name: String,
        transport: UInt32 = kAudioDeviceTransportTypeUSB
    ) -> SlashVibeUACAudioDeviceDescriptor {
        SlashVibeUACAudioDeviceDescriptor(
            uid: uid,
            name: name,
            manufacturer: "SlashVibe",
            transportType: transport,
            modelUID: "SlashVibe-UAC2",
            vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
            productID: SlashVibeUACDeviceCatalog.slashVibeScreenProductID,
            productName: "SlashVibe-Board"
        )
    }
}
