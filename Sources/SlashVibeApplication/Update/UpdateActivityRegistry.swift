import Foundation
import SlashVibeDomain

/// Update activity mutual exclusion registry: software update and device firmware OTA are either-or,
/// and neither is admitted while recording/transcription is in progress (isVoiceBusy is wired by the composition layer to the voice session source of truth).
/// begin/end must be paired; an in-process source of truth that disappears with the process and is not persisted to disk.
public actor UpdateActivityRegistry {
    private let isVoiceBusy: @Sendable () async -> Bool
    private var holder: UpdateActivityKind?

    public init(isVoiceBusy: @escaping @Sendable () async -> Bool) {
        self.isVoiceBusy = isVoiceBusy
    }

    public func begin(_ kind: UpdateActivityKind) async throws {
        let voiceBusy = await isVoiceBusy()
        if let holder { throw UpdateActivityConflictError.busy(with: holder) }
        if voiceBusy { throw UpdateActivityConflictError.voiceBusy }
        holder = kind
    }

    public func end(_ kind: UpdateActivityKind) {
        if holder == kind { holder = nil }
    }

    public func activeKinds() -> Set<UpdateActivityKind> {
        guard let holder else { return [] }
        return [holder]
    }
}
