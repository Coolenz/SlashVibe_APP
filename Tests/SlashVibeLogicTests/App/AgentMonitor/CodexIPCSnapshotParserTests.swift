import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// `CodexIPCSnapshotParser`: `thread-stream-state-changed` snapshot frame → pending question.
/// Sample shapes follow the snapshot frame shape observed on a real device.
@Suite struct CodexIPCSnapshotParserTests {

    @Test func parsesPendingUserInputPreservingRequestIDType() throws {
        let payload = snapshotFrame(conversationID: "conv-1", requests: [
            [
                "id": 12,
                "method": "item/tool/requestUserInput",
                "params": [
                    "threadId": "conv-1", "turnId": "turn-a", "itemId": "item_a",
                    "questions": [
                        [
                            "id": "test_question",
                            "header": "Framework",
                            "question": "Which build system?",
                            "isOther": false, "isSecret": false,
                            "options": [
                                ["label": "SwiftPM (Recommended)", "description": "recommended"],
                                ["label": "Xcode project"],
                            ],
                        ] as [String: Any],
                    ],
                ] as [String: Any],
            ],
        ])

        let snapshot = try #require(CodexIPCSnapshotParser.parse(framePayload: payload))
        #expect(snapshot.conversationID == "conv-1")
        #expect(snapshot.pendingQuestions.count == 1)
        let pending = try #require(snapshot.pendingQuestions.first)
        #expect(pending.conversationID == "conv-1")
        #expect(pending.requestID == .int(12))
        #expect(pending.questions.count == 1)
        let question = try #require(pending.questions.first)
        #expect(question.id == "test_question")
        #expect(question.text == "Which build system?")
        #expect(question.optionLabels == ["SwiftPM (Recommended)", "Xcode project"])

        // A string requestID is kept as is (the same type must be sent back on write-back).
        let stringIDPayload = snapshotFrame(conversationID: "conv-2", requests: [
            [
                "id": "req-string-id",
                "method": "item/tool/requestUserInput",
                "params": ["questions": [["id": "q1", "question": "Text?", "options": []]]] as [String: Any],
            ],
        ])
        let stringIDSnapshot = try #require(CodexIPCSnapshotParser.parse(framePayload: stringIDPayload))
        #expect(stringIDSnapshot.pendingQuestions.first?.requestID == .string("req-string-id"))
    }

    @Test func collectsApprovalFamilyForObservation() throws {
        // Approval-family methods are collected shape-agnostically (they do not enter the question channel).
        let payload = snapshotFrame(conversationID: "conv-3", requests: [
            [
                "id": 7,
                "method": "item/commandExecution/requestApproval",
                "params": ["command": "rm -rf build"] as [String: Any],
            ],
            [
                "id": "file-req-1",
                "method": "item/fileChange/requestApproval",
                "params": ["path": "/tmp/a.swift"] as [String: Any],
            ],
        ])
        let snapshot = try #require(CodexIPCSnapshotParser.parse(framePayload: payload))
        #expect(snapshot.pendingQuestions.isEmpty)
        #expect(snapshot.pendingApprovals.count == 2)

        let command = try #require(snapshot.pendingApprovals.first { $0.method == "item/commandExecution/requestApproval" })
        #expect(command.requestID == .int(7))
        let decoded = try #require(
            JSONSerialization.jsonObject(with: command.rawParams) as? [String: Any]
        )
        #expect(decoded["command"] as? String == "rm -rf build")

        let fileChange = try #require(snapshot.pendingApprovals.first { $0.method == "item/fileChange/requestApproval" })
        #expect(fileChange.requestID == .string("file-req-1"))
    }

    @Test func skipsRequestsWithoutParsableIDOrQuestions() throws {
        // An approval missing requestID: the whole entry is skipped.
        let approvalPayload = snapshotFrame(conversationID: "conv-6", requests: [
            [
                "method": "item/commandExecution/requestApproval",
                "params": ["command": "x"] as [String: Any],
            ],
        ])
        let approvalSnapshot = try #require(CodexIPCSnapshotParser.parse(framePayload: approvalPayload))
        #expect(approvalSnapshot.pendingApprovals.isEmpty)

        // A question request with empty questions: produces no pending question.
        let questionsPayload = snapshotFrame(conversationID: "conv-4", requests: [
            [
                "id": 9,
                "method": "item/tool/requestUserInput",
                "params": ["questions": []] as [String: Any],
            ],
        ])
        let questionsSnapshot = try #require(CodexIPCSnapshotParser.parse(framePayload: questionsPayload))
        #expect(questionsSnapshot.pendingQuestions.isEmpty)
    }

    @Test func returnsNilForNonSnapshotFrames() {
        let response = CodexIPCFrameCodec.encode([
            "type": "response",
            "requestId": "abc",
            "resultType": "success",
            "result": ["clientId": "x"],
        ])
        #expect(CodexIPCSnapshotParser.parse(framePayload: response ?? Data()) == nil)
        #expect(CodexIPCSnapshotParser.parse(framePayload: Data("not json".utf8)) == nil)
    }

    // MARK: - Fixtures

    /// Build a state-changed snapshot frame; requests[] is supplied by the parameter.
    private func snapshotFrame(conversationID: String, requests: [[String: Any]]) -> Data {
        let frame: [String: Any] = [
            "type": "broadcast",
            "method": "thread-stream-state-changed",
            "version": 11,
            "sourceClientId": "desktop-owner",
            "params": [
                "conversationId": conversationID,
                "change": [
                    "type": "snapshot",
                    "revision": 5,
                    "conversationState": [
                        "id": conversationID,
                        "hostId": "local",
                        "turns": [[String: Any]](),
                        "requests": requests,
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
        return try! JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
    }
}
