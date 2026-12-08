import Foundation
@testable import SlashVibeInfrastructure
import Testing

/// Unread-list parsing (pure function): multi-level identity / host flattening, three-state return semantics.
/// The owner that reads the file and diffs it against its baseline is `CodexGlobalStateOwnerTests`, in `Integration/`: it is
/// driven by real files and FSEvents.
@Suite struct CodexGlobalStateParserTests {

    private func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    @Test func flattensUnreadAcrossIdentitiesAndHosts() throws {
        let data = try encode([
            "electron-thread-read-state-v1": [
                "unreadByIdentity": [
                    "identity-a": [
                        "local:host-1": ["thread-1", "thread-2"],
                        "local:host-2": ["thread-2", "thread-3"],
                    ],
                    "identity-b": [
                        "local:host-1": ["thread-4"],
                    ],
                ] as [String: Any],
            ]
        ])
        #expect(
            CodexGlobalStateParser.unreadThreadIDs(from: data)
                == ["thread-1", "thread-2", "thread-3", "thread-4"],
            "multi-level identity×host flattened to a union"
        )
    }

    @Test func malformedBranchesAreSkippedNotFatal() throws {
        // A malformed single identity / host shape only skips that branch; the rest is flattened as usual.
        let data = try encode([
            "electron-thread-read-state-v1": [
                "unreadByIdentity": [
                    "identity-a": ["local:host": ["thread-1"]],
                    "identity-b": ["local:host": "not-a-list"],
                    "identity-c": "not-a-map",
                ] as [String: Any],
            ]
        ])
        #expect(CodexGlobalStateParser.unreadThreadIDs(from: data) == ["thread-1"])
    }
}
