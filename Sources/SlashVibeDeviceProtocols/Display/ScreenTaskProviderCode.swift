/// Screen V6 task field 1, defined by `slashvibe_provider_t`. See
/// docs/modules/Device/links/SV-cdc-display-downlink.md, "Snapshot downlink and acknowledgement".
public enum ScreenTaskProviderCode: UInt8, Sendable, Codable {
    case unknown = 0
    case claudeCode = 1
    case codexCLI = 2
    case geminiCLI = 3
    case codexApp = 5
    case grokBot = 13
}
