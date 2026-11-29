import Foundation

/// Localized chrome for illustrative app windows; no external service calls.
enum OnboardingMockCopy {
    static var newChat: String { String(localized: LocalizedStringResource("onboarding.mockUI.newChat", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var search: String { String(localized: LocalizedStringResource("onboarding.mockUI.search", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var library: String { String(localized: LocalizedStringResource("onboarding.mockUI.library", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var chats: String { String(localized: LocalizedStringResource("onboarding.mockUI.chats", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var practice: String { String(localized: LocalizedStringResource("onboarding.mockUI.practice", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var share: String { String(localized: LocalizedStringResource("onboarding.mockUI.share", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var ask: String { String(localized: LocalizedStringResource("onboarding.mockUI.ask", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var tools: String { String(localized: LocalizedStringResource("onboarding.mockUI.tools", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var inbox: String { String(localized: LocalizedStringResource("onboarding.mockUI.inbox", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var starred: String { String(localized: LocalizedStringResource("onboarding.mockUI.starred", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var sent: String { String(localized: LocalizedStringResource("onboarding.mockUI.sent", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var drafts: String { String(localized: LocalizedStringResource("onboarding.mockUI.drafts", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var compose: String { String(localized: LocalizedStringResource("onboarding.mockUI.compose", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var newMessage: String { String(localized: LocalizedStringResource("onboarding.mockUI.newMessage", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var to: String { String(localized: LocalizedStringResource("onboarding.mockUI.to", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var subject: String { String(localized: LocalizedStringResource("onboarding.mockUI.subject", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var send: String { String(localized: LocalizedStringResource("onboarding.mockUI.send", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var searchMail: String { String(localized: LocalizedStringResource("onboarding.mockUI.searchMail", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mailSubject: String { String(localized: LocalizedStringResource("onboarding.mockUI.mailSubject", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mailBody: String { String(localized: LocalizedStringResource("onboarding.mockUI.mailBody", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var documentTitle: String { String(localized: LocalizedStringResource("onboarding.mockUI.documentTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var file: String { String(localized: LocalizedStringResource("onboarding.mockUI.file", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var edit: String { String(localized: LocalizedStringResource("onboarding.mockUI.edit", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var view: String { String(localized: LocalizedStringResource("onboarding.mockUI.view", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var insert: String { String(localized: LocalizedStringResource("onboarding.mockUI.insert", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var format: String { String(localized: LocalizedStringResource("onboarding.mockUI.format", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var help: String { String(localized: LocalizedStringResource("onboarding.mockUI.help", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var normalText: String { String(localized: LocalizedStringResource("onboarding.mockUI.normalText", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var docHeading: String { String(localized: LocalizedStringResource("onboarding.mockUI.docHeading", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var docBody: String { String(localized: LocalizedStringResource("onboarding.mockUI.docBody", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var home: String { String(localized: LocalizedStringResource("onboarding.mockUI.home", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var activity: String { String(localized: LocalizedStringResource("onboarding.mockUI.activity", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var later: String { String(localized: LocalizedStringResource("onboarding.mockUI.later", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var channels: String { String(localized: LocalizedStringResource("onboarding.mockUI.channels", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var directMessages: String { String(localized: LocalizedStringResource("onboarding.mockUI.directMessages", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var messages: String { String(localized: LocalizedStringResource("onboarding.mockUI.messages", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var messageChannel: String { String(localized: LocalizedStringResource("onboarding.mockUI.messageChannel", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var slackBody: String { String(localized: LocalizedStringResource("onboarding.mockUI.slackBody", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var slackReply: String { String(localized: LocalizedStringResource("onboarding.mockUI.slackReply", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var example: String { String(localized: LocalizedStringResource("onboarding.mockUI.example", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var formatting: String { String(localized: LocalizedStringResource("onboarding.mockUI.formatting", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
}
