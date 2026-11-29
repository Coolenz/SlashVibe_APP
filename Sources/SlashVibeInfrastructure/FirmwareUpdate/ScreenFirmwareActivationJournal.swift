import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor ScreenFirmwareActivationJournal: ScreenFirmwareActivationJournalStore {
    public let fileURL: URL

    private let fileManager: FileManager
    private let synchronizeFile: @Sendable (FileHandle) throws -> Void
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        fileURL: URL,
        fileManager: FileManager = .default,
        synchronizeFile: @escaping @Sendable (FileHandle) throws -> Void = {
            try $0.synchronize()
        }
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.synchronizeFile = synchronizeFile
    }

    public func load() throws -> ScreenFirmwareActivationRecord? {
        switch try storedState() {
        case .empty, .resolved:
            return nil
        case .pending(let record):
            return record
        }
    }

    public func archiveFailedUpdate() async throws {
        do { try FirmwareActivationArchive.move(fileURL) }
        catch { throw ScreenFirmwareActivationError.activationJournalUnreadable(error.localizedDescription) }
    }

    public func reserve(
        _ record: ScreenFirmwareActivationRecord
    ) throws -> ScreenFirmwareActivationReservation {
        switch try storedState() {
        case .pending(let existing):
            return .existing(existing)
        case .empty, .resolved:
            try writePending(record)
            return .reserved
        }
    }

    public func resolve(operationID: UUID) throws -> Bool {
        switch try storedState() {
        case .pending(let record) where record.operationID == operationID:
            try writeResolvedAtomically(operationID)
            return true
        case .resolved(let resolvedOperationID) where resolvedOperationID == operationID:
            return true
        case .empty, .pending, .resolved:
            return false
        }
    }

    public func markBundleEndAttempted(operationID: UUID) throws -> ScreenFirmwareActivationRecord {
        guard case .pending(var record) = try storedState(), record.operationID == operationID,
              record.bundle != nil, record.bundle?.activationEndAttempted == false else {
            throw ScreenFirmwareActivationError.activationOutcomeUnknown("Bundle END is already attempted or journal identity changed.")
        }
        record.bundle?.activationEndAttempted = true
        try writePending(record)
        return record
    }

    private func storedState() throws -> StoredState {
        guard fileManager.fileExists(atPath: fileURL.path) else { return .empty }
        let data = try Data(contentsOf: fileURL)
        if let stored = try? decoder.decode(StoredJournal.self, from: data) {
            return try stored.state()
        }
        // Accept journals written by the pre-release activation slice.
        return .pending(try decoder.decode(ScreenFirmwareActivationRecord.self, from: data))
    }

    private func writePending(_ record: ScreenFirmwareActivationRecord) throws {
        try writeAtomically(.pending(record), requireDirectorySync: true)
    }

    private func writeResolvedAtomically(_ operationID: UUID) throws {
        // Once rename succeeds, either state is safe after a crash: pending keeps
        // blocking, while resolved reflects device evidence already verified.
        try writeAtomically(.resolved(operationID), requireDirectorySync: false)
    }

    private func writeAtomically(
        _ state: StoredState,
        requireDirectorySync: Bool
    ) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        let temporaryURL = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        let data = try encoder.encode(StoredJournal(state))
        guard fileManager.createFile(atPath: temporaryURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        do {
            let handle = try FileHandle(forWritingTo: temporaryURL)
            do {
                try handle.write(contentsOf: data)
                try synchronizeFile(handle)
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }

            let result = temporaryURL.path.withCString { source in
                fileURL.path.withCString { destination in
                    Darwin.rename(source, destination)
                }
            }
            guard result == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            do {
                try synchronizeDirectory(directory)
            } catch where !requireDirectorySync {
                // The rename already committed a safe resolved state. If the
                // directory entry is lost on crash, the pending state returns.
            }
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    private func synchronizeDirectory(_ directory: URL) throws {
        let descriptor = directory.path.withCString {
            Darwin.open($0, O_RDONLY | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(descriptor) }
        guard Darwin.fsync(descriptor) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

private enum StoredState: Equatable {
    case empty
    case pending(ScreenFirmwareActivationRecord)
    case resolved(UUID)
}

private struct StoredJournal: Codable {
    private enum Phase: String, Codable {
        case pending
        case resolved
    }

    private let formatVersion: Int
    private let phase: Phase
    private let record: ScreenFirmwareActivationRecord?
    private let operationID: UUID?

    init(_ state: StoredState) {
        switch state {
        case .empty:
            preconditionFailure("Empty activation state must not be persisted")
        case .pending(let record):
            // Older Apps must not decode a bundle as an App-only activation.
            formatVersion = record.bundle == nil ? 1 : 2
            phase = .pending
            self.record = record
            operationID = nil
        case .resolved(let operationID):
            formatVersion = 1
            phase = .resolved
            record = nil
            self.operationID = operationID
        }
    }

    func state() throws -> StoredState {
        guard formatVersion == 1 || formatVersion == 2 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        switch phase {
        case .pending:
            guard let record, operationID == nil,
                  (formatVersion == 2) == (record.bundle != nil) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .pending(record)
        case .resolved:
            guard record == nil, let operationID else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .resolved(operationID)
        }
    }
}
