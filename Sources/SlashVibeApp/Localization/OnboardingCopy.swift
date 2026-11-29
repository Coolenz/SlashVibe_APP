import Foundation

enum OnboardingCopy {
    static var keysTitle: String { L10n.string("onboarding.tutorial.keysTitle", table: "AppOnboarding") }
    static var keysSubtitle: String { L10n.string("onboarding.tutorial.keysSubtitle", table: "AppOnboarding") }
    static var keyRecord: String { L10n.string("onboarding.tutorial.keyRecord", table: "AppOnboarding") }
    static var keySend: String { L10n.string("onboarding.tutorial.keySend", table: "AppOnboarding") }
    static var keyCancel: String { L10n.string("onboarding.tutorial.keyCancel", table: "AppOnboarding") }
    static func keyLabel(_ number: String) -> String { L10n.string("onboarding.tutorial.keyLabel", table: "AppOnboarding", arguments: [number]) }
    static var skipPermissionsTitle: String { L10n.string("onboarding.tutorial.skipPermissionsTitle", table: "AppOnboarding") }
    static var skipPermissionsContinue: String { L10n.string("onboarding.tutorial.skipPermissionsContinue", table: "AppOnboarding") }
    static var skipPermissionsBack: String { L10n.string("onboarding.tutorial.skipPermissionsBack", table: "AppOnboarding") }
    static func missingPermissionsSummary(_ names: String) -> String { L10n.string("onboarding.tutorial.missingPermissionsSummary", table: "AppOnboarding", arguments: [names]) }
    static var microphoneOff: String { L10n.string("onboarding.tutorial.microphoneOff", table: "AppOnboarding") }
    static var accessibilityOff: String { L10n.string("onboarding.tutorial.accessibilityOff", table: "AppOnboarding") }
    static var screenOff: String { L10n.string("onboarding.tutorial.screenOff", table: "AppOnboarding") }
    static var submittedFeedback: String { L10n.string("onboarding.tutorial.submittedFeedback", table: "AppOnboarding") }
    static func openFromListSubtitle(sessionTitle: String) -> String { L10n.string("onboarding.tutorial.openFromListSubtitle", table: "AppOnboarding", arguments: [sessionTitle]) }
    static var clarificationEmpty: String { L10n.string("onboarding.tutorial.clarificationEmpty", table: "AppOnboarding") }
    static var clarificationFailure: String { L10n.string("onboarding.tutorial.clarificationFailure", table: "AppOnboarding") }
    static var clarificationBoth: String { L10n.string("onboarding.tutorial.clarificationBoth", table: "AppOnboarding") }
    static var returnListTitle: String { L10n.string("onboarding.tutorial.returnListTitle", table: "AppOnboarding") }
    static func returnListSubtitle(sessionTitle: String) -> String { L10n.string("onboarding.tutorial.returnListSubtitle", table: "AppOnboarding", arguments: [sessionTitle]) }
    static var waitingPriorityTitle: String { L10n.string("onboarding.tutorial.waitingPriorityTitle", table: "AppOnboarding") }
    static func waitingPrioritySubtitle(sessionTitle: String) -> String { L10n.string("onboarding.tutorial.waitingPrioritySubtitle", table: "AppOnboarding", arguments: [sessionTitle]) }
    static var freshnessRule: String { L10n.string("onboarding.tutorial.freshnessRule", table: "AppOnboarding") }
    static var focusRule: String { L10n.string("onboarding.tutorial.focusRule", table: "AppOnboarding") }
    static var clarificationTitle: String { L10n.string("onboarding.tutorial.clarificationTitle", table: "AppOnboarding") }
    static var clarificationSubtitle: String { L10n.string("onboarding.tutorial.clarificationSubtitle", table: "AppOnboarding") }
    static var clarificationHint: String { L10n.string("onboarding.tutorial.clarificationHint", table: "AppOnboarding") }
    static var waitingTitle: String { L10n.string("onboarding.tutorial.waitingTitle", table: "AppOnboarding") }
    static var waitingPrompt: String { L10n.string("onboarding.tutorial.waitingPrompt", table: "AppOnboarding") }
    static var waitingContext: String { L10n.string("onboarding.tutorial.waitingContext", table: "AppOnboarding") }
    static var confirmHint: String { L10n.string("onboarding.tutorial.confirmHint", table: "AppOnboarding") }
    static var practiceTitle: String { L10n.string("onboarding.tutorial.practiceTitle", table: "AppOnboarding") }
    static var practiceContextPrompt: String { L10n.string("onboarding.tutorial.practiceContextPrompt", table: "AppOnboarding") }
    static var practiceContext: String { L10n.string("onboarding.tutorial.practiceContext", table: "AppOnboarding") }
    static var suggestedPrompt: String { L10n.string("onboarding.tutorial.suggestedPrompt", table: "AppOnboarding") }
    static var suggestedPromptLabel: String { L10n.string("onboarding.tutorial.suggestedPromptLabel", table: "AppOnboarding") }
    static var practiceReceived: String { L10n.string("onboarding.tutorial.practiceReceived", table: "AppOnboarding") }
    static var practiceConfirmed: String { L10n.string("onboarding.tutorial.practiceConfirmed", table: "AppOnboarding") }
    static var captureHint: String { L10n.string("onboarding.tutorial.captureHint", table: "AppOnboarding") }
    static var sendHint: String { L10n.string("onboarding.tutorial.sendHint", table: "AppOnboarding") }
    static var cancelOrUndoHint: String { L10n.string("onboarding.tutorial.cancelOrUndoHint", table: "AppOnboarding") }
    static var originalPlaceholder: String { L10n.string("onboarding.tutorial.originalPlaceholder", table: "AppOnboarding") }
    static var learningConfirm: String { String(localized: LocalizedStringResource("onboarding.tutorial.learningConfirm", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var anyControl: String { String(localized: LocalizedStringResource("onboarding.tutorial.anyControl", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var connectionTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.connectionTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var connectController: String { String(localized: LocalizedStringResource("onboarding.tutorial.connectController", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var autoContinue: String { String(localized: LocalizedStringResource("onboarding.tutorial.autoContinue", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var motionPreview: String { String(localized: LocalizedStringResource("onboarding.tutorial.motionPreview", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var motionRecord: String { String(localized: LocalizedStringResource("onboarding.tutorial.motionRecord", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var motionSubmit: String { String(localized: LocalizedStringResource("onboarding.tutorial.motionSubmit", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var motionCancel: String { String(localized: LocalizedStringResource("onboarding.tutorial.motionCancel", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }

    static var gettingStarted: String { String(localized: LocalizedStringResource("onboarding.tutorial.gettingStarted", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var next: String { L10n.string("onboarding.tutorial.next", table: "AppOnboarding") }
    static var completePracticeToContinue: String { L10n.string("onboarding.tutorial.completePracticeToContinue", table: "AppOnboarding") }
    static var back: String { String(localized: LocalizedStringResource("onboarding.tutorial.back", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var skip: String { String(localized: LocalizedStringResource("onboarding.tutorial.skip", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var prepareTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.prepareTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var prepareSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.prepareSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var getStarted: String { String(localized: LocalizedStringResource("onboarding.tutorial.getStarted", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var deviceReady: String { String(localized: LocalizedStringResource("onboarding.tutorial.deviceReady", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var connectDevice: String { String(localized: LocalizedStringResource("onboarding.tutorial.connectDevice", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var readyTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.readyTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var readySubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.readySubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var capabilities: String { String(localized: LocalizedStringResource("onboarding.tutorial.capabilities", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var openApp: String { String(localized: LocalizedStringResource("onboarding.tutorial.openApp", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var finishExamplesHint: String { L10n.string("onboarding.tutorial.finishExamplesHint", table: "AppOnboarding") }
    static var startUsingHint: String { L10n.string("onboarding.tutorial.startUsingHint", table: "AppOnboarding") }
    static var statusTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.statusTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var statusSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.statusSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var button2: String { String(localized: LocalizedStringResource("onboarding.tutorial.button2", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var statusAction: String { String(localized: LocalizedStringResource("onboarding.tutorial.statusAction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var voiceTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.voiceTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var voiceSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.voiceSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var collectionTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.collectionTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var collectionSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.collectionSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var splitTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.splitTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var splitSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.splitSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var continueButton: String { String(localized: LocalizedStringResource("onboarding.tutorial.continueButton", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var scenariosTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.scenariosTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var scenariosSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.scenariosSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var email: String { String(localized: LocalizedStringResource("onboarding.tutorial.email", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var document: String { String(localized: LocalizedStringResource("onboarding.tutorial.document", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var chat: String { String(localized: LocalizedStringResource("onboarding.tutorial.chat", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var emailText: String { String(localized: LocalizedStringResource("onboarding.tutorial.emailText", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var documentText: String { String(localized: LocalizedStringResource("onboarding.tutorial.documentText", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var chatText: String { String(localized: LocalizedStringResource("onboarding.tutorial.chatText", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var scenariosHint: String { String(localized: LocalizedStringResource("onboarding.tutorial.scenariosHint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var reviewContext: String { String(localized: LocalizedStringResource("onboarding.tutorial.reviewContext", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var onDevice: String { String(localized: LocalizedStringResource("onboarding.tutorial.onDevice", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var microphone: String { String(localized: LocalizedStringResource("onboarding.tutorial.microphone", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var microphoneHint: String { String(localized: LocalizedStringResource("onboarding.tutorial.microphoneHint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var accessibility: String { String(localized: LocalizedStringResource("onboarding.tutorial.accessibility", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var accessibilityHint: String { String(localized: LocalizedStringResource("onboarding.tutorial.accessibilityHint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var screen: String { String(localized: LocalizedStringResource("onboarding.tutorial.screen", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var screenHint: String { String(localized: LocalizedStringResource("onboarding.tutorial.screenHint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var enabled: String { String(localized: LocalizedStringResource("onboarding.tutorial.enabled", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var enable: String { String(localized: LocalizedStringResource("onboarding.tutorial.enable", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockPrompt: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockPrompt", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockReply: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockReply", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var original: String { String(localized: LocalizedStringResource("onboarding.tutorial.original", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var voiceRetry: String { String(localized: LocalizedStringResource("onboarding.tutorial.voiceRetry", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var recording: String { String(localized: LocalizedStringResource("onboarding.tutorial.recording", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var voiceAction: String { String(localized: LocalizedStringResource("onboarding.tutorial.voiceAction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var button1: String { String(localized: LocalizedStringResource("onboarding.tutorial.button1", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var down: String { String(localized: LocalizedStringResource("onboarding.tutorial.down", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var up: String { String(localized: LocalizedStringResource("onboarding.tutorial.up", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var left: String { String(localized: LocalizedStringResource("onboarding.tutorial.left", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var upDown: String { String(localized: LocalizedStringResource("onboarding.tutorial.upDown", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var right: String { String(localized: LocalizedStringResource("onboarding.tutorial.right", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var requestAction: String { String(localized: LocalizedStringResource("onboarding.tutorial.requestAction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var resultAction: String { String(localized: LocalizedStringResource("onboarding.tutorial.resultAction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var selectTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.selectTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static func selectSubtitle(sessionTitle: String) -> String { L10n.string("onboarding.tutorial.selectSubtitle", table: "AppOnboarding", arguments: [sessionTitle]) }
    static var detailTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.detailTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static func detailSubtitle(sessionTitle: String) -> String { L10n.string("onboarding.tutorial.detailSubtitle", table: "AppOnboarding", arguments: [sessionTitle]) }
    static var scrollTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.scrollTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var scrollSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.scrollSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var returnToPracticeTitle: String { L10n.string("onboarding.tutorial.returnToPracticeTitle", table: "AppOnboarding") }
    static var openTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.openTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static func openSubtitle(sessionTitle: String) -> String { L10n.string("onboarding.tutorial.openSubtitle", table: "AppOnboarding", arguments: [sessionTitle]) }
    static var requestTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.requestTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var requestSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.requestSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var voiceSubmittedHint: String { L10n.string("onboarding.tutorial.voiceSubmittedHint", table: "AppOnboarding") }
    static func resultBrowseSubtitle(sessionTitle: String) -> String {
        L10n.string("onboarding.tutorial.resultBrowseSubtitle", table: "AppOnboarding", arguments: [sessionTitle])
    }
    static var clarificationResultTitle: String { L10n.string("onboarding.tutorial.clarificationResultTitle", table: "AppOnboarding") }
    static var resultTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.resultTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static func resultSubtitle(sessionTitle: String) -> String {
        L10n.string("onboarding.tutorial.resultSubtitle", table: "AppOnboarding", arguments: [sessionTitle])
    }
    static var reconnect: String { String(localized: LocalizedStringResource("onboarding.tutorial.reconnect", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var moreFocus: String { String(localized: LocalizedStringResource("onboarding.tutorial.moreFocus", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var recordingTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.recordingTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var recordingSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.recordingSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var recordingCaption: String { String(localized: LocalizedStringResource("onboarding.tutorial.recordingCaption", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockQuestion: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockQuestion", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockAnswer: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockAnswer", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockFollowup: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockFollowup", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockPlaceholder: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockPlaceholder", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockApproval: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockApproval", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockThought: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockThought", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockGenerating: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockGenerating", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mockShare: String { String(localized: LocalizedStringResource("onboarding.tutorial.mockShare", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var practiceOnly: String { String(localized: LocalizedStringResource("onboarding.tutorial.practiceOnly", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var focusEnter: String { String(localized: LocalizedStringResource("onboarding.tutorial.focusEnter", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var focusInput: String { String(localized: LocalizedStringResource("onboarding.tutorial.focusInput", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var tapTest: String { String(localized: LocalizedStringResource("onboarding.tutorial.tapTest", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var holdTest: String { String(localized: LocalizedStringResource("onboarding.tutorial.holdTest", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var cancelTest: String { String(localized: LocalizedStringResource("onboarding.tutorial.cancelTest", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var tapInstruction: String { String(localized: LocalizedStringResource("onboarding.tutorial.tapInstruction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var holdInstruction: String { String(localized: LocalizedStringResource("onboarding.tutorial.holdInstruction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var cancelInstruction: String { String(localized: LocalizedStringResource("onboarding.tutorial.cancelInstruction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var submitInstruction: String { String(localized: LocalizedStringResource("onboarding.tutorial.submitInstruction", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var practiceIncomplete: String { String(localized: LocalizedStringResource("onboarding.tutorial.practiceIncomplete", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mappingTitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.mappingTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var mappingSubtitle: String { String(localized: LocalizedStringResource("onboarding.tutorial.mappingSubtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var chooseReply: String { String(localized: LocalizedStringResource("onboarding.tutorial.chooseReply", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var exampleReply: String { String(localized: LocalizedStringResource("onboarding.tutorial.exampleReply", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var originalTranscription: String { String(localized: LocalizedStringResource("onboarding.tutorial.originalTranscription", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
    static var enterTest: String { String(localized: LocalizedStringResource("onboarding.tutorial.enterTest", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main)) }
}
