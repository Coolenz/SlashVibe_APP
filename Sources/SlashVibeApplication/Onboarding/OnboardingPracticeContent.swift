import Foundation

/// One practice conversation shared by the Mac preview and the device board.
/// The App supplies localized values; these are fixtures, never account data.
public struct OnboardingPracticeContent: Equatable, Sendable {
    public let title: String
    public let prompt: String
    public let context: String
    public let suggestedPrompt: String
    public let received: String
    public let confirmed: String
    public let waitingTitle: String
    public let waitingPrompt: String
    public let waitingContext: String
    public let clarificationOptions: [String]

    public init(title: String, prompt: String, context: String, suggestedPrompt: String,
                received: String, confirmed: String,
                waitingTitle: String = "Confirm and continue",
                waitingPrompt: String = "Ready to continue this practice?",
                waitingContext: String = "Which error case should be covered first?",
                clarificationOptions: [String] = ["Empty result", "Failed request", "Cover both"]) {
        precondition(clarificationOptions.count == 3, "Tutorial clarification requires three options")
        self.title = title
        self.prompt = prompt
        self.context = context
        self.suggestedPrompt = suggestedPrompt
        self.received = received
        self.confirmed = confirmed
        self.waitingTitle = waitingTitle
        self.waitingPrompt = waitingPrompt
        self.waitingContext = waitingContext
        self.clarificationOptions = clarificationOptions
    }

    public static let english = OnboardingPracticeContent(
        title: "Review the error paths",
        prompt: "Keep the existing API, return structure and function names. Only change empty-value handling and error paths.",
        context: "The caller needs the same response shape on success and failure. Keep the existing API, return structure and function names.\n\nFor an empty result, return the existing empty value explicitly. Check missing fields before reading them, and keep valid results unchanged.\n\nFor a failed request, preserve the useful error information. Keep the retry limited to the failed operation and avoid unrelated changes.\n\nAdd tests for empty results and failed requests. Check that both paths keep the same response shape. Open this conversation on your Mac to add a constraint by voice.",
        suggestedPrompt: "Add a test for empty results and one for a failed request. Keep the existing function names.",
        received: "I’ll apply this request to the error-path review.",
        confirmed: "I’ll continue with the selected test coverage."
    )
}
