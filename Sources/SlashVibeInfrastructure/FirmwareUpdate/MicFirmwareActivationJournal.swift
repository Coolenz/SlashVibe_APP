import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor MicFirmwareActivationJournal: MicFirmwareActivationJournalStore {
    private struct Stored: Codable {
        let version: Int
        let pending: MicFirmwareActivationRecord?
        let resolvedOperationID: UUID?
    }
    private let url: URL

    public init(url: URL) { self.url = url }

    public func archiveFailedUpdate() async throws {
        do { try FirmwareActivationArchive.move(url) }
        catch { throw MicFirmwareJournalError.writeFailed(error.localizedDescription) }
    }

    public func load() throws -> MicFirmwareActivationRecord? {
        do {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let stored = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: url))
            guard stored.version == 1, (stored.pending != nil) != (stored.resolvedOperationID != nil) else { throw MicFirmwareJournalError.unreadable("unsupported version") }
            if let record = stored.pending {
                guard record.image.target != .p4, record.image.revision ?? 0 > 0,
                      record.image.byteCount > 0, record.image.sha256.count == 64 else {
                    throw MicFirmwareJournalError.unreadable("invalid activation identity")
                }
            }
            return stored.pending
        } catch let error as MicFirmwareJournalError { throw error }
        catch { throw MicFirmwareJournalError.unreadable(error.localizedDescription) }
    }

    public func reserve(_ record: MicFirmwareActivationRecord) throws {
        guard try load() == nil else { throw MicFirmwareJournalError.pendingActivation }
        try write(Stored(version: 1, pending: record, resolvedOperationID: nil))
    }

    public func resolve(operationID: UUID) throws {
        guard try load()?.operationID == operationID else { throw MicFirmwareJournalError.identityMismatch }
        try write(Stored(version: 1, pending: nil, resolvedOperationID: operationID))
    }

    private func write(_ stored: Stored) throws {
        let directory = url.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".mic-ota-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bytes = try JSONEncoder().encode(stored)
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil,
                attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            defer { try? FileManager.default.removeItem(at: temporary) }
            let handle = try FileHandle(forWritingTo: temporary)
            do { try handle.write(contentsOf: bytes); try handle.synchronize(); try handle.close() }
            catch { try? handle.close(); throw error }
            guard rename(temporary.path, url.path) == 0 else { throw POSIXError(.EIO) }
            let fd = open(directory.path, O_RDONLY)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            defer { close(fd) }
            guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
        } catch { throw MicFirmwareJournalError.writeFailed(error.localizedDescription) }
    }
}
