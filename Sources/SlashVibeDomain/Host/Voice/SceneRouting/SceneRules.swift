import Foundation

/// Scene classification rule set (for rule data and evolution see scene-routing.md "Scene determination" and "rule source").
/// The four scene sets do not overlap under contains semantics (locked by data-layer tests);
/// classification stops at the first hit in the order ai > email > workIm > personalChat > other.
/// `aiContextRecipe` is the AX screen context quota for AI scenes (delivered in the same format bundled / remote);
/// nearbyContentRecipes for non-AI scenes are not in the rules (leftover remote keys are ignored).
public struct SceneRules: Sendable, Equatable {
    public let recognizedApps: [RecognizedApp]
    public let aiPatterns: [String]
    public let emailPatterns: [String]
    public let workImPatterns: [String]
    public let personalChatPatterns: [String]
    /// Browser Bundle IDs that can read the address bar URL (only these apps try to read the URL).
    public let browserUrlReaders: [String]
    /// AX screen context quota for AI scenes. When neither remote nor bundled delivers it, falls back to the compile-time default (the same value as the bundled JSON).
    public let aiContextRecipe: AIContextRecipe

    public init(
        recognizedApps: [RecognizedApp],
        aiPatterns: [String],
        emailPatterns: [String],
        workImPatterns: [String],
        personalChatPatterns: [String],
        browserUrlReaders: [String],
        aiContextRecipe: AIContextRecipe = .defaults
    ) {
        self.recognizedApps = recognizedApps
        self.aiPatterns = aiPatterns
        self.emailPatterns = emailPatterns
        self.workImPatterns = workImPatterns
        self.personalChatPatterns = personalChatPatterns
        self.browserUrlReaders = browserUrlReaders
        self.aiContextRecipe = aiContextRecipe
    }
}
