import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite("CodexHookTrustWriter")
struct CodexHookTrustWriterTests {

    private let hooksJSONPath = "/Users/user/.codex/hooks.json"
    private let marker = "# slashvibe-codex-managed"

    /// Against a measurement on a local 0.149.x: the installer's current output shape (matcher "", timeout 45)
    /// and its normalized identity hash. An algorithm change blows up here.
    @Test
    func trustHashMatchesVerifiedAlgorithm() {
        let identity: [String: Any] = [
            "event_name": "session_start",
            "matcher": "",
            "hooks": [[
                "type": "command",
                "command": "'/Users/user/Library/Application Support/SlashVibe/hook-relay' --source codex"
                    + " --socket-path '/Users/user/Library/Application Support/SlashVibe/AgentMonitor/state/codex-cli.sock'"
                    + " # slashvibe-codex-managed",
                "async": false,
                "timeout": 45,
            ] as [String: Any]] as [Any],
        ]
        #expect(
            CodexHookTrustWriter.trustHash(of: identity)
                == "sha256:898505eaec8b8d5f8376d841fae3e65f37263b88f48c1e723a2738f7ffb29679"
        )
    }

    /// Regression sample derived from a real pre_tool_use:0:0 entry that `/hooks` left in config.toml;
    /// the user path is anonymized, so the expected hash is recomputed for the anonymized hooks.json.
    @Test
    func trustHashMatchesRealObservedEntry() throws {
        let command = "'/Users/user/Library/Application Support/SlashVibe/hook-relay' --source codex"
            + " --socket-path '/Users/user/Library/Application Support/SlashVibe/AgentMonitor/state/codex-cli.sock'"
            + " # # slashvibe-codex-managed"
        let data = try JSONSerialization.data(withJSONObject: [
            "hooks": [
                "PreToolUse": [[
                    "matcher": ".*",
                    "hooks": [["type": "command", "command": command, "timeout": 45]],
                ]] as [Any],
            ],
        ] as [String: Any])
        let entries = try CodexHookTrustWriter.trustEntries(
            hooksJSONData: data,
            hooksJSONPath: hooksJSONPath,
            marker: marker
        )
        #expect(entries.count == 1)
        #expect(entries[0].key == "\(hooksJSONPath):pre_tool_use:0:0")
        #expect(
            entries[0].trustedHash
                == "sha256:5002b9880a02ae87ec1f7cb50f1a673b11454e9ff3007632d003cf6ff17e7654"
        )
    }

    /// matcher normalization (mirrors Codex `matcher_pattern_for_event`): UserPromptSubmit / Stop
    /// do not support matchers, so whatever hooks.json configures ("" / ".*"), the identity contains no matcher
    /// field; matcher-supporting events (SessionStart) are kept as is. Measured regression: when this step was missed
    /// during normalization, the user_prompt_submit / stop trust entries with matcher "" were judged by Codex as a hash
    /// mismatch, and the /hooks trust button reproduced it (`.*` events were unaffected, which let it slip through).
    @Test
    func identityDropsMatcherForMatcherUnsupportedEvents() {
        let handler = ["type": "command", "command": "relay \(marker)", "timeout": 45] as [String: Any]

        for event in ["user_prompt_submit", "stop"] {
            for matcher in [nil, "", ".*"] {
                let identity = CodexHookTrustWriter.normalizedIdentity(
                    eventLabel: event,
                    matcher: matcher,
                    handler: handler
                )
                #expect(identity["matcher"] == nil, "\(event) matcher \(matcher ?? "nil") should be dropped")
            }
            // Same identity as a group that never had a matcher key: the hash is identical
            let fromEmpty = CodexHookTrustWriter.trustHash(
                of: CodexHookTrustWriter.normalizedIdentity(eventLabel: event, matcher: "", handler: handler)
            )
            let fromAbsent = CodexHookTrustWriter.trustHash(
                of: CodexHookTrustWriter.normalizedIdentity(eventLabel: event, matcher: nil, handler: handler)
            )
            #expect(fromEmpty == fromAbsent)
        }

        let sessionStart = CodexHookTrustWriter.normalizedIdentity(
            eventLabel: "session_start",
            matcher: "",
            handler: handler
        )
        #expect(sessionStart["matcher"] as? String == "")
    }

    /// When a third-party group comes first, our group's index is resolved by actual position; unknown events are skipped.
    @Test
    func trustEntriesResolveIndicesAfterThirdPartyGroups() throws {
        let ours = ["type": "command", "command": "relay --x \(marker)", "timeout": 45] as [String: Any]
        let thirdParty = ["type": "command", "command": "other-tool hook", "timeout": 10] as [String: Any]
        let data = try JSONSerialization.data(withJSONObject: [
            "hooks": [
                "PostToolUse": [
                    ["matcher": ".*", "hooks": [thirdParty]],
                    ["matcher": "", "hooks": [ours]],
                ] as [Any],
                "NotAnEvent": [["hooks": [ours]]] as [Any],
            ],
        ] as [String: Any])
        let entries = try CodexHookTrustWriter.trustEntries(
            hooksJSONData: data,
            hooksJSONPath: hooksJSONPath,
            marker: marker
        )
        #expect(entries.count == 1)
        #expect(entries[0].key == "\(hooksJSONPath):post_tool_use:1:0")
    }

    /// Merge idempotence: a new key appends a subtable; an existing key has its hash updated in place and never produces a second entry.
    @Test
    func mergingTrustEntriesIsIdempotent() throws {
        let initial = "[projects.\"/tmp\"]\ntrust_level = \"trusted\"\n\n[hooks.state]\n".data(using: .utf8)!
        let entryA = CodexHookTrustWriter.TrustEntry(key: "\(hooksJSONPath):stop:0:0", trustedHash: "sha256:aa")
        let entryAUpdated = CodexHookTrustWriter.TrustEntry(key: "\(hooksJSONPath):stop:0:0", trustedHash: "sha256:bb")
        let entryB = CodexHookTrustWriter.TrustEntry(key: "\(hooksJSONPath):stop:1:0", trustedHash: "sha256:cc")

        let first = CodexHookTrustWriter.mergingTrustEntries([entryA, entryB], intoConfigTomlData: initial)
        #expect(first.toString().contains("[hooks.state.\"\(hooksJSONPath):stop:0:0\"]"))
        #expect(first.toString().contains("trusted_hash = \"sha256:aa\""))

        // In-place update: only one section remains for the same key, with the hash replaced
        let second = CodexHookTrustWriter.mergingTrustEntries([entryAUpdated], intoConfigTomlData: first)
        #expect(second.toString().ranges(of: "stop:0:0").count == 1)
        #expect(second.toString().contains("trusted_hash = \"sha256:bb\""))
        #expect(!second.toString().contains("sha256:aa"))
        #expect(second.toString().contains("sha256:cc"))
    }

    /// Removal deletes only the subtable of the exact key; third-party trust entries are unaffected.
    @Test
    func removingTrustEntriesOnlyTouchesExactKeys() {
        let text = """
        [hooks.state."/Users/user/.codex/hooks.json:stop:0:0"]
        trusted_hash = "sha256:aa"

        [hooks.state."/Users/user/.codex/hooks.json:stop:1:0"]
        trusted_hash = "sha256:cc"
        """
        let updated = CodexHookTrustWriter.removingTrustEntries(
            keys: ["/Users/user/.codex/hooks.json:stop:0:0"],
            fromConfigTomlData: text.data(using: .utf8)!
        )
        let result = String(data: updated, encoding: .utf8) ?? ""
        #expect(!result.contains("sha256:aa"))
        #expect(result.contains("stop:1:0"))
        #expect(result.contains("sha256:cc"))
    }

    /// Read-only trust check: all present → empty; a missing key or hash mismatch → reports the corresponding expected entry.
    @Test
    func missingTrustEntriesReportsAbsentAndMismatchedHashes() throws {
        let ours = ["type": "command", "command": "relay \(marker)", "timeout": 45] as [String: Any]
        let hooksData = try JSONSerialization.data(withJSONObject: [
            "hooks": [
                "SessionStart": [["matcher": "", "hooks": [ours]]] as [Any],
                "Stop": [["hooks": [ours]]] as [Any],
            ],
        ] as [String: Any])
        let sessionKey = "\(hooksJSONPath):session_start:0:0"
        let stopKey = "\(hooksJSONPath):stop:0:0"
        let expected = try CodexHookTrustWriter.trustEntries(
            hooksJSONData: hooksData, hooksJSONPath: hooksJSONPath, marker: marker
        )
        let sessionHash = try #require(expected.first { $0.key == sessionKey }?.trustedHash)
        let stopHash = try #require(expected.first { $0.key == stopKey }?.trustedHash)

        // All present: empty (key present and hash matches)
        let trusted = """
        [hooks.state."\(sessionKey)"]
        trusted_hash = "\(sessionHash)"

        [hooks.state."\(stopKey)"]
        trusted_hash = "\(stopHash)"
        """
        #expect(try CodexHookTrustWriter.missingTrustEntries(
            hooksJSONData: hooksData, hooksJSONPath: hooksJSONPath, marker: marker,
            configTomlData: trusted.data(using: .utf8)!
        ).isEmpty)

        // stop entry missing entirely + session hash mismatch (a third-party group inserted before it makes the hash stale)
        let partial = """
        [hooks.state."\(sessionKey)"]
        trusted_hash = "sha256:stale"
        """
        let missing = try CodexHookTrustWriter.missingTrustEntries(
            hooksJSONData: hooksData, hooksJSONPath: hooksJSONPath, marker: marker,
            configTomlData: partial.data(using: .utf8)!
        )
        #expect(missing.map(\.key).sorted() == [sessionKey, stopKey].sorted())
        #expect(missing.first { $0.key == sessionKey }?.trustedHash == sessionHash)

        // config.toml does not exist (empty data): all expected entries count as missing
        let fromEmpty = try CodexHookTrustWriter.missingTrustEntries(
            hooksJSONData: hooksData, hooksJSONPath: hooksJSONPath, marker: marker,
            configTomlData: Data()
        )
        #expect(fromEmpty.count == expected.count)
    }

    /// Version gate: blocks only versions below 0.129.0 (no upper bound — a routine Codex update must not interrupt trust);
    /// a prerelease version (0.151.0-alpha.7.1) is compared by its numeric triple.
    /// Stubs always reproduce the real output shape (trailing newline): a missing newline once let the whole group of tests stay green while
    /// production was bound to fail (see versionParsingAcceptsRealCLITrailingNewline).
    @Test
    func versionGateAcceptsSupportedAndRejectsOldOrMissingVersions() throws {
        #expect(throws: CodexHookTrustWriter.TrustError.unsupportedCodexVersion("0.128.9")) {
            try CodexHookTrustWriter.assertVersionSupported(process: { "codex-cli 0.128.9\n" })
        }
        #expect(throws: CodexHookTrustWriter.TrustError.codexBinaryMissing) {
            try CodexHookTrustWriter.assertVersionSupported(process: { nil })
        }
        try CodexHookTrustWriter.assertVersionSupported(process: { "codex-cli 0.149.1\n" })
    }

    /// A codex not found on the GUI PATH is the measured root cause of "one-click trust keeps failing": the CLI bundled in ChatGPT.app
    /// outputs a prerelease version number, and both parsing and the version gate must accept it.
    /// Measured regression: the real `codex --version` output ends with a newline ("codex-cli 0.153.4\n"),
    /// and when the trailing newline sticks to the version token during tokenization, `Int("4\n")` yields nil and the probe is misjudged as
    /// codexBinaryMissing and one-click trust fails. A stub without the trailing newline cannot expose this, so the stub
    /// must reproduce the real output shape.
    /// Output that is entirely unrecognizable (neither nil nor containing a triple token) must be distinguished from "binary missing":
    /// a false codexBinaryMissing would send troubleshooting toward PATH / install location (measured pitfall).
    @Test
    func versionGateDistinguishesUnparsableOutputFromMissingBinary() {
        #expect(throws: CodexHookTrustWriter.TrustError.codexVersionUnparsable("codex-cli gibberish\n")) {
            try CodexHookTrustWriter.assertVersionSupported(process: { "codex-cli gibberish\n" })
        }
        #expect(
            CodexHookTrustWriter.parseVersion(fromOutput: "codex-cli 0.153.4\n")?.description == "0.153.4"
        )
    }

    /// Empty output = no usable binary: a candidate binary whose stdout has no version, and a PATH fallback that finds no command
    /// (env exit code 127, empty stdout) both look like this; classifying it as an unparseable version would send troubleshooting to the parser.
    /// The trust version gate and the quota app-server's install location candidates must share one source (`CodexCLILocator`);
    /// if the trust side lacks the 0.158.x desktop package's new layout path, self-healing fails silently on machines with the new layout.
    @Test
    func binaryCandidatesShareLocatorWithQuotaClient() {
        #expect(CodexHookTrustWriter.codexBinaryCandidates == CodexCLILocator.executableCandidates)
        #expect(CodexHookTrustWriter.codexBinaryCandidates.contains(
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
        ))
        #expect(CodexHookTrustWriter.codexBinaryCandidates.contains(
            "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex"
        ))
    }

    /// timeout normalization: session_end is clamped to 1...3, the rest default to 600 with a lower bound of 1.
}

private extension Data {
    func toString() -> String {
        String(data: self, encoding: .utf8) ?? ""
    }
}
