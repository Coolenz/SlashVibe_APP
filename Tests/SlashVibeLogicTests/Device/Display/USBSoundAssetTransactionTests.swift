import Foundation
import SlashVibeDeviceProtocols
import Testing

/// Body of the sound-asset transaction of address 1.
@Suite
struct USBSoundAssetTransactionTests {
    @Test
    func theSharedVectorsMatchTheTransactionLayout() throws {
        let begin = try USBSharedVectors.payload(named: "sound_begin")
        #expect(Data([0x34]) + USBSoundAssetTransaction.beginPayload(
            slot: .ready,
            requestID: 9,
            length: 4,
            sha256: Data(begin.suffix(32))
        ) == begin)

        let data = try USBSharedVectors.payload(named: "sound_data")
        #expect(Data([0x35]) + USBSoundAssetTransaction.dataPayload(
            slot: .ready,
            requestID: 9,
            offset: 0,
            bytes: Data([0x7E, 0x7D, 0x00, 0x00])
        ) == data)

        let end = try USBSharedVectors.payload(named: "sound_end")
        #expect(Data([0x36]) + USBSoundAssetTransaction.commandPayload(
            slot: .ready,
            requestID: 9
        ) == end)

        #expect(USBSoundAssetTransaction.result(from: try USBSharedVectors.payload(named: "sound_result"))
            == USBSoundAssetResult(slot: .ready, requestID: 9, errorCode: 0))

        // The slot byte and the 32-bit request number are laid out in the same fixed header in the last two frames too.
        #expect(USBSoundAssetTransaction.dataPayload(
            slot: .startup, requestID: 0x1234_5678, offset: 44, bytes: Data([0xAA, 0xBB])
        ) == Data([0x00, 0x78, 0x56, 0x34, 0x12, 0x2C, 0x00, 0x00, 0x00, 0xAA, 0xBB]))
        #expect(USBSoundAssetTransaction.commandPayload(slot: .error, requestID: 0x1234_5678)
            == Data([0x03, 0x78, 0x56, 0x34, 0x12]))

        // The slot and error code in the result pass through as is; a negative error code is not a zero value.
        #expect(USBSoundAssetTransaction.result(from: resultBody(slot: .attention, requestID: 7, code: 0x103))?.errorCode == 0x103)
        #expect(USBSoundAssetTransaction.result(from: resultBody(slot: .startup, requestID: 8, code: -1))?.errorCode == -1)
    }

    @Test
    func malformedResultsAreRejected() {
        #expect(USBSoundAssetTransaction.result(from: Data()) == nil)
        #expect(USBSoundAssetTransaction.result(from: Data(resultBody(
            slot: .ready,
            requestID: 1,
            code: 0
        ).dropLast())) == nil)
        #expect(USBSoundAssetTransaction.result(from: Data([
            0x34, 0x02, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])) == nil)
        #expect(USBSoundAssetTransaction.result(from: Data(resultBody(
            slot: .ready,
            requestID: 1,
            code: 0
        ).prefix(9))) == nil)
        #expect(USBSoundAssetTransaction.result(from: Data([
            0x38, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])) == nil)
    }

    private func resultBody(
        slot: ScreenSoundSlot,
        requestID: UInt32,
        code: Int32
    ) -> Data {
        var body = Data([USBDeviceBusinessType.soundAssetResult.rawValue, slot.rawValue])
        body.append(USBBinaryCodec.uint32(requestID))
        body.append(USBBinaryCodec.uint32(UInt32(bitPattern: code)))
        return body
    }
}
