import SlashVibeDomain
import SwiftUI

enum RecordsTimeFormatting {
    static func string(from date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month().day().hour().minute().locale(AppLocale.resolutionLocale))
        }
        return date.formatted(.dateTime.year().month().day().hour().minute().locale(AppLocale.resolutionLocale))
    }
}
