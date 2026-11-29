import SlashVibeDomain
import SwiftUI

enum RecordsPolishPresentation: Equatable {
    case polished
    case noChanges
    case failed
    case disabled

    var text: String {
        switch self {
        case .polished:
            L10n.AppRecords.recordsBadgePolished
        case .noChanges:
            L10n.AppRecords.recordsBadgeNoChanges
        case .failed:
            L10n.AppRecords.recordsBadgePolishFailed
        case .disabled:
            L10n.AppRecords.recordsBadgePolishDisabled
        }
    }

    var color: Color {
        switch self {
        case .polished:
            Theme.Colors.logoAccent
        case .noChanges, .disabled:
            Theme.Colors.textMuted
        case .failed:
            Theme.Colors.error
        }
    }
}
