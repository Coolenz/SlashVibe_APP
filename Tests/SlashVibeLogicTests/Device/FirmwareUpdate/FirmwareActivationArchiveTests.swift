import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing

@Suite
struct FirmwareActivationArchiveTests {
    @Test(arguments: [DeviceFirmwareTarget.p4, .rx, .tx], [false, true])
    func explicitRecoveryPreservesValidAndCorruptRecords(target: DeviceFirmwareTarget, corrupt: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("activation-archive-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activation.json")
        let screen = ScreenFirmwareActivationJournal(fileURL: url)
        let mic = MicFirmwareActivationJournal(url: url)
        if corrupt {
            try Data("unreadable journal; preserve these bytes".utf8).write(to: url)
        } else if target == .p4 {
            _ = try await screen.reserve(.init(operationID: UUID(), imageSHA256: String(repeating: "a", count: 64),
                imageProjectName: "screen", imageVersion: "1", imageByteCount: 1, targetPartition: "ota_1", createdAt: Date()))
        } else {
            try await mic.reserve(.init(operationID: UUID(), image: .init(target: target, productID: "mic", version: "1",
                revision: 1, byteCount: 1, sha256: String(repeating: "a", count: 64))))
        }
        let original = try Data(contentsOf: url)
        if target == .p4 {
            try await screen.archiveFailedUpdate()
            #expect(try await screen.load() == nil)
            try await screen.archiveFailedUpdate()
        } else {
            try await mic.archiveFailedUpdate()
            #expect(try await mic.load() == nil)
            try await mic.archiveFailedUpdate()
        }
        let archived = try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("Archived"), includingPropertiesForKeys: nil)
        #expect(archived.count == 1)
        #expect(try Data(contentsOf: #require(archived.first)) == original)
    }

    @Test
    func archiveFailureDoesNotLoseTheActiveRecord() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("activation-archive-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("activation.json")
        let bytes = Data("preserve me".utf8)
        try bytes.write(to: url)
        try Data("not a directory".utf8).write(to: directory.appendingPathComponent("Archived"))
        let journal = ScreenFirmwareActivationJournal(fileURL: url)
        await #expect(throws: (any Error).self) { try await journal.archiveFailedUpdate() }
        #expect(try Data(contentsOf: url) == bytes)
    }
}
