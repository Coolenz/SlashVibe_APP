import Testing
@testable import SlashVibeInfrastructure

/// `ClaudeSessionHolding.isInteractive`: interactive-entrypoint decision matrix (blocklist strategy:
/// whole known non-interactive families are excluded, unknown values pass). Value domain calibration: design/claude.md, section "Claude →
/// Headless entry filtering".
@Suite struct ClaudeSessionHoldingTests {

    /// Row = (entrypoint, kind, interactive); `"-"` means the field is missing. Four partitions (interactive entrypoints /
    /// SDK family / non-interactive kinds / unknown values passed through) are combined into one representative row table. `claude-desktop`+`bg`:
    /// environment inheritance pollutes the entrypoint marker into desktop's background-task shape (kind still self-reports truthfully).
    @Test(arguments: [
        ("cli", "interactive", true),
        ("claude-desktop", "interactive", true),
        ("claude-desktop-3p", "interactive", true),
        ("claude-vscode", "-", true),
        ("sdk-cli", "-", false),
        ("sdk-ts", "-", false),
        ("sdk-py", "-", false),
        ("claude-desktop", "bg", false),
        ("cli", "daemon", false),
        ("-", "daemon-worker", false),
        ("some-future-entrypoint", "interactive", true),
        ("cli", "some-future-kind", true),
        ("-", "-", true),
    ])
    func isInteractiveTable(entrypoint: String, kind: String, expected: Bool) {
        #expect(isInteractive(
            entrypoint: entrypoint == "-" ? nil : entrypoint,
            kind: kind == "-" ? nil : kind
        ) == expected)
    }

    private func isInteractive(entrypoint: String?, kind: String?) -> Bool {
        ClaudeSessionHolding.isInteractive(
            ClaudeSessionRegistryEntry(
                pid: 1,
                productSessionID: "session-id",
                entrypoint: entrypoint,
                startedAt: nil,
                kind: kind
            )
        )
    }
}
