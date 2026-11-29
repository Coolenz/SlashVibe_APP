import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for address 5 maintenance frames. Vectors are shared with the firmware side; the list is in `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBMaintenanceFrameTests {
    private struct Vector: Decodable {
        let name: String
        let address: UInt8
        let payloadHex: String
    }

    @Test
    func sharedVectorsDecodeIntoTypedRequestsAndResults() throws {
        let bridge = USBMaintenanceBridgeStatus(
            state: 3, detail: 0, nextOffset: 192, maximumChunkLength: 192, revision: 1234)
        let expected: [String: USBMaintenanceResult] = [
            "screen_ota_data_ack": .init(operation: .screenData, sequence: 7,
                                         detail: .acknowledgement(argument: 512, acceptedLength: 2)),
            "screen_ota_end_ack": .init(operation: .screenEnd, sequence: 8,
                                        detail: .acknowledgement(argument: 514, acceptedLength: 0)),
            "screen_ota_done": .init(operation: .screenEnd, sequence: 8,
                                     detail: .screenDone(written: 514, partition: "ota_1")),
            "tx_bridge_status": .init(operation: .controllerStatus, sequence: 17, detail: .bridge(bridge)),
            "rx_bridge_status": .init(operation: .receiverStatus, sequence: 17, detail: .bridge(bridge)),
        ]
        let vectors = try maintenanceVectors()
        #expect(vectors.count >= expected.count + 1)
        for vector in vectors {
            let body = hex(vector.payloadHex)
            if vector.name == "screen_ota_data" {
                // Last two bytes at offset 512: 7e 7d in the data are the frame layer's flag byte and escape byte, and are ordinary data in the maintenance body;
                // the ACK echoes the offset and block length.
                let request = try USBMaintenanceRequest(
                    operation: .screenData, sequence: 7, argument: 512, payload: Data([0x7E, 0x7D]))
                #expect(request.encoded() == body)
                #expect(USBMaintenanceRequest(body: body) == request)
            } else {
                #expect(try USBMaintenanceCodec.decodeResult(body) == expected[vector.name], "\(vector.name)")
            }
        }
    }

    @Test
    func capabilitiesCarryTheResourceLayoutOnlyWhenFlag3IsSet() throws {
        let basic = Data([0x85, 0x01, 0x39, 0x05, 0x00, 0x02, 0x63, 0x00])
        #expect(try USBMaintenanceCodec.decodeResult(basic) == USBMaintenanceResult(
            operation: .capabilities, sequence: 0x0539,
            detail: .capabilities(.init(maximumBlockLength: 512, flags: 0x63, resources: nil))))

        var extended = Data([0x85, 0x01, 0x2A, 0x00, 0x00, 0x02, 0x7F, 0x00, 0x01])
        extended += littleEndian(0x380000)
        extended += littleEndian(0x300000)
        extended += try ScreenUIResourceBundleCodec.digest(ScreenUIResourceBundleCodec.layout)
        extended += Data("real_v6_boe_3_97_no_small".utf8)
        let layout = USBMaintenanceResourceLayout(
            schema: 1, assetSlotByteCount: 0x380000, appSlotByteCount: 0x300000,
            layoutSHA256: ScreenUIResourceBundleCodec.layout, profile: "real_v6_boe_3_97_no_small")
        let result = try USBMaintenanceCodec.decodeResult(extended)
        #expect(result == USBMaintenanceResult(
            operation: .capabilities, sequence: 42,
            detail: .capabilities(.init(maximumBlockLength: 512, flags: 0x7F, resources: layout))))
        guard case .capabilities(let capabilities) = result.detail else {
            Issue.record("expected capabilities")
            return
        }
        #expect(capabilities.supportsScreenOTA && capabilities.supportsControllerOTA
            && capabilities.supportsReceiverOTA && capabilities.supportsUIResources
            && capabilities.supportsWorkflowDisplay)
        #expect(capabilities.resources?.isSupported == true)
    }

    @Test
    func resourceStatusCarriesTheBundleIDOnlyForAnActiveTransaction() throws {
        let header = Data([0x86, 0x64, 0x44, 0x33, 0x01, 0x00, 0x01, 0x01])
        let idle = header + littleEndian(2048) + littleEndian(1024) + littleEndian(4096)
        #expect(try USBMaintenanceCodec.decodeResult(idle) == USBMaintenanceResult(
            operation: .resourceStatus, sequence: 0x3344,
            detail: .resources(.init(
                state: 1, runningSlot: 0, configuredSlot: 1, targetSlot: 1,
                accepted: 2048, durable: 1024, expected: 4096, bundleID: nil))))

        let bundleID = Data(repeating: 0xAB, count: 32)
        let active = idle + bundleID
        let decoded = try USBMaintenanceCodec.decodeResult(active)
        guard case .resources(let status) = decoded.detail else {
            Issue.record("expected resource status")
            return
        }
        #expect(status.bundleID == bundleID)
        #expect(status.state == USBResourceTransactionStatus.receivingState)
    }

    @Test
    func rejectionCarriesTheErrorCodeAndReason() throws {
        let body = Data([0x81, 0x13, 0x2C, 0x01]) + littleEndian(USBMaintenanceESPError.invalidState)
            + Data("bundle abort requires reconciliation".utf8)
        let result = try USBMaintenanceCodec.decodeResult(body)
        #expect(result.operation == .screenAbort)
        #expect(result.detail.rejectionDescription
            == "ESP_ERR_INVALID_STATE: bundle abort requires reconciliation")
        #expect(USBMaintenanceESPError.name(USBMaintenanceESPError.fail) == "ESP_FAIL")
        #expect(USBMaintenanceESPError.name(0x1234) == "0x00001234")
    }

    @Test(arguments: malformedResults())
    func rejectsResultsOutsideTheFirmwareLayout(_ label: String, body: Data) {
        #expect(throws: USBMaintenanceFrameError.self, "\(label)") {
            try USBMaintenanceCodec.decodeResult(body)
        }
    }

    @Test
    func requestsTheDeviceWouldDropAreRejectedBeforeEncoding() {
        #expect(throws: USBMaintenanceFrameError.zeroSequence) {
            try USBMaintenanceRequest(operation: .screenData, sequence: 0)
        }
        #expect(throws: USBMaintenanceFrameError.payloadTooLarge(513)) {
            try USBMaintenanceRequest(operation: .screenData, sequence: 1, payload: Data(repeating: 1, count: 513))
        }
        #expect(USBMaintenanceRequest(body: Data([0x11, 0x07, 0x00])) == nil)
        #expect(USBMaintenanceRequest(body: Data([0x11, 0x00, 0x00, 0, 0, 0, 0])) == nil)
        #expect(USBMaintenanceRequest(
            body: Data([0x11, 0x01, 0x00, 0, 0, 0, 0]) + Data(repeating: 1, count: 513)) == nil)
        #expect(USBMaintenanceRequest(body: Data([0x99, 0x01, 0x00, 0, 0, 0, 0])) == nil)
        #expect(USBMaintenanceRequest(body: Data([0x11, 0x01, 0x00, 0, 0, 0, 0]) + Data(repeating: 1, count: 512)) != nil)
    }

    /// Replies whose structure does not match the firmware contract, and the rule each one violates.
    private static func malformedResults() -> [(String, Data)] {
        let ack = Data([0x80, 0x11])
        let zeroSequence = Data([0x80, 0x11, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x00])
        let shortAcknowledgement = Data([0x80, 0x11, 0x07, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02])
        let unknownOperation = Data([0x80, 0x99, 0x01, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x00])
        let unknownKind = Data([0x87, 0x14, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let shortRejection = Data([0x81, 0x11, 0x07, 0x00, 0xFF, 0xFF, 0xFF])
        let statusHeader = Data([0x82, 0x14, 0x01, 0x00])
        let emptyPartitionStatus = statusHeader + Data([0x01, 0x00]) + littleEndian(10) + littleEndian(20)
        let writtenOverExpected = statusHeader + Data([0x01, 0x00]) + littleEndian(21) + littleEndian(20) + Data("ota_1".utf8)
        let statusFlagOutOfRange = statusHeader + Data([0x02, 0x00]) + littleEndian(0) + littleEndian(20) + Data("ota_1".utf8)
        let emptyPartitionDone = Data([0x83, 0x12, 0x08, 0x00]) + littleEndian(514)
        let shortBridge = Data([0x84, 0x24, 0x11, 0x00, 0x03, 0x00]) + littleEndian(192) + Data([0xC0, 0x00, 0xD2, 0x04, 0x00])
        let shortCapabilities = Data([0x85, 0x01, 0x01, 0x00, 0x00, 0x02, 0x67])
        let resourcesFlagWithoutLayout = Data([0x85, 0x01, 0x01, 0x00, 0x00, 0x02, 0x6B, 0x00])
        let noResourcesFlagWithExtraBytes = Data([0x85, 0x01, 0x01, 0x00, 0x00, 0x02, 0x63, 0x00, 0x00])
        let resourceHeader = Data([0x86, 0x64, 0x01, 0x00])
        let wrongResourceLength = resourceHeader + Data(repeating: 0, count: 17)
        let slotOutOfRange = resourceHeader + Data([0x00, 0x07, 0x01, 0x01]) + Data(repeating: 0, count: 12)
        return [
            ("shorter than reply header", ack),
            ("sequence is zero", zeroSequence),
            ("ACK shorter than 10 bytes", shortAcknowledgement),
            ("echoes unknown operation", unknownOperation),
            ("unknown reply kind", unknownKind),
            ("error reply shorter than 8 bytes", shortRejection),
            ("status partition name empty", emptyPartitionStatus),
            ("status written exceeds expected", writtenOverExpected),
            ("status flag out of range", statusFlagOutOfRange),
            ("DONE partition name empty", emptyPartitionDone),
            ("bridge status shorter than 16 bytes", shortBridge),
            ("capabilities shorter than 8 bytes", shortCapabilities),
            ("resources flag set but no layout", resourcesFlagWithoutLayout),
            ("no resources flag but extra bytes", noResourcesFlagWithExtraBytes),
            ("wrong resource status length", wrongResourceLength),
            ("resource status slot out of range", slotOutOfRange),
        ]
    }

    private func maintenanceVectors() throws -> [Vector] {
        let data = try Data(contentsOf: DeviceProtocolFixturePaths.url(named: "usb-pw-hdlc-v1-vectors.json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Vector].self, from: data).filter { $0.address == 5 }
    }

    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}

private func littleEndian(_ value: UInt32) -> Data {
    Data((0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
}
