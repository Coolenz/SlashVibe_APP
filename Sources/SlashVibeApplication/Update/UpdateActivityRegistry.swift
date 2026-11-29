import Foundation
import SlashVibeDomain

/// Update activity mutual exclusion registry: software update and device firmware OTA are either-or,
/// and neither is admitted while recording/transcription is in progress (isVoiceBusy is wired by the composition layer to the voice session source of truth).
/// begin/end must be paired; an in-process source of truth that disappears with the process and is not persisted to disk.
public actor UpdateActivityRegistry {
    private let isVoiceBusy: @Sendable () async -> Bool
    private var holders: Set<UpdateActivityKind> = []

    public init(isVoiceBusy: @escaping @Sendable () async -> Bool) {
        self.isVoiceBusy = isVoiceBusy
    }

    public func begin(_ kind: UpdateActivityKind) async throws {
        if let other = holders.first(where: { $0 != kind }) {
            throw UpdateActivityConflictError.busy(with: other)
        }
        if await isVoiceBusy() {
            throw UpdateActivityConflictError.voiceBusy
        }
        holders.insert(kind)
    }

    public func end(_ kind: UpdateActivityKind) {
        holders.remove(kind)
    }

    public func activeKinds() -> Set<UpdateActivityKind> {
        holders
    }
}
