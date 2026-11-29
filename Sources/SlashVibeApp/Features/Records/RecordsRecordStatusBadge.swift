import SlashVibeDomain
import SwiftUI

struct RecordsRecordStatusBadge: View {

    @Environment(\.locale) private var interfaceLocale
    let record: DictationRecord

    var body: some View {
        let _ = interfaceLocale
        if let polish = record.recordsPolishPresentation {
            RecordsDotLabel(text: polish.text, color: polish.color)
        } else if let style = record.recordsStatusStyle {
            RecordsDotLabel(text: style.text, color: style.color)
        }
    }
}
