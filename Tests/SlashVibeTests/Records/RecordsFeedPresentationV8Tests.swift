import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeApp

@Suite("RecordsFeedPresentationV8")
struct RecordsFeedPresentationV8Tests {
    struct PresentationRow: CustomTestStringConvertible, Sendable {
        let name: String
        let polishChanged: Bool?
        let polishStatus: VoicePolishStatus?
        let expectedPolish: RecordsPolishPresentation
        let expectedOriginal: RecordsOriginalPresentation

        var testDescription: String { name }
    }

    @Test(arguments: [
        PresentationRow(
            name: "polished", polishChanged: true, polishStatus: .ok,
            expectedPolish: .polished, expectedOriginal: .transcript("ASR original")),
        PresentationRow(
            name: "no changes", polishChanged: false, polishStatus: .ok,
            expectedPolish: .noChanges, expectedOriginal: .matchesDelivery),
        PresentationRow(
            name: "failed", polishChanged: false, polishStatus: .failed,
            expectedPolish: .failed, expectedOriginal: .matchesDelivery),
        PresentationRow(
            name: "disabled", polishChanged: nil, polishStatus: nil,
            expectedPolish: .disabled, expectedOriginal: .matchesDelivery),
    ])
    func deliveredRecordsProjectPolishStateAndOriginalDisclosure(row: PresentationRow) {
        let record = record(polishChanged: row.polishChanged, polishStatus: row.polishStatus)
        #expect(record.recordsPolishPresentation == row.expectedPolish)
        #expect(record.recordsOriginalPresentation == row.expectedOriginal)
    }

    private func record(
        polishChanged: Bool?,
        polishStatus: VoicePolishStatus?
    ) -> DictationRecord {
        DictationRecord(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1),
            duration: 1,
            rawText: "ASR original",
            polishedText: polishChanged == true ? "Polished delivery" : nil,
            audioFileName: "record.wav",
            polishChanged: polishChanged,
            polishStatus: polishStatus
        )
    }

}
