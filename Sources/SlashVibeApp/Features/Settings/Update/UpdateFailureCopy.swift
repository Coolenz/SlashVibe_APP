import SlashVibeDomain

/// UI copy mapping for update-type failures: mutual-exclusion conflicts (recording / another update in progress) are turned into user semantics,
/// and other failures display localizedDescription as is.
enum UpdateFailureCopy {
    static func describe(_ error: any Error) -> String {
        if let conflict = error as? UpdateActivityConflictError {
            switch conflict {
            case .voiceBusy: return CreatorCopy.updateConflictVoiceBusy
            case .busy(let kind):
                return kind == .softwareUpdate
                    ? CreatorCopy.updateConflictSoftwareBusy
                    : CreatorCopy.updateConflictFirmwareBusy
            }
        }
        return error.localizedDescription
    }
}
