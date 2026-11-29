import Foundation
import SlashVibeDomain
import Testing

/// Byte-level contract regression tests for `CodexAsyncQuestionParser`.
///
/// Authority: codex-contracts.md "Lifecycle and writeback contract of async questions" (C06).
/// The desktop compares question identity by **string equality** (answered detection + banner collapse),
/// so the identity string must be byte-for-byte identical to the desktop's `JSON.stringify` output — compact, no space after commas.
/// Counter-example confirmed by sampling: the probe once hand-sent an identity string with spaces (`[\"tool\", \"id\", 0]`),
/// the model can read it (the answer is still delivered), but the desktop banner does not match — exactly the drift to block here.
@Suite struct AsyncQuestionParserTests {

    private let itemID = "call_nmdty6sOUyZa37ajClNO2sul"

    @Test
    func questionKeyIsByteExactWithDesktopJSONStringify() {
        // Output of the desktop's JSON.stringify(["request_user_input_async","call_x",0]):
        // compact, no space after commas.
        #expect(
            CodexAsyncQuestionParser.questionKey(messageItemID: itemID, index: 0)
                == "[\"request_user_input_async\",\"\(itemID)\",0]"
        )
        #expect(
            CodexAsyncQuestionParser.questionKey(messageItemID: itemID, index: 2)
                == "[\"request_user_input_async\",\"\(itemID)\",2]"
        )
    }

    @Test
    func questionKeyEscapesQuotesAndBackslashes() {
        #expect(
            CodexAsyncQuestionParser.questionKey(messageItemID: "a\"b\\c", index: 0)
                == "[\"request_user_input_async\",\"a\\\"b\\\\c\",0]"
        )
    }

    @Test
    func messageItemIDAcceptsSpacedIdentity() {
        // Probes / external sources may emit identity strings with spaces (the JSON is still valid); parsing must tolerate them.
        let spaced = "[\"request_user_input_async\", \"\(itemID)\", 0]"
        #expect(CodexAsyncQuestionParser.messageItemID(fromQuestionKey: spaced) == itemID)
    }

    @Test(arguments: [
        "[\"other_tool\",\"call_x\",0]",
        "plain-text-key",
        "[\"request_user_input_async\",\"only-two\"]",
        "",
    ])
    func messageItemIDRejectsForeignKeys(key: String) {
        #expect(CodexAsyncQuestionParser.messageItemID(fromQuestionKey: key) == nil)
    }

    @Test
    func envelopeTextMatchesDesktopSerializerShape() {
        let text = CodexAsyncQuestionParser.envelopeText([
            .init(
                questionKey: "[\"request_user_input_async\",\"\(itemID)\",0]",
                question: "Question text",
                answer: "As expected"
            )
        ])
        #expect(text.hasPrefix("<send_user_message_question_reply>\n"))
        #expect(text.hasSuffix("\n</send_user_message_question_reply>"))
        #expect(
            text.contains(
                "{\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"\(itemID)\\\",0]\""
                    + ",\"question\":\"Question text\",\"answer\":\"As expected\"}"
            )
        )
    }

    @Test
    func parseEnvelopeAcceptsDesktopSingleObjectPayload() {
        // The desktop schema allows a single object to be auto-promoted to an array.
        let text = """
        <send_user_message_question_reply>
        {"questionItemId":"[\\"request_user_input_async\\",\\"call_x\\",0]","question":"Q","answer":"A"}
        </send_user_message_question_reply>
        """
        let parsed = CodexAsyncQuestionParser.parseEnvelope(text)
        #expect(parsed?.count == 1)
        #expect(parsed?.first?.answer == "A")
    }

    @Test
    func parseEnvelopeAcceptsSampledSpacedPayload() {
        // Real-device sampled payload (identity string with spaces) — parsing and reduction must still hold.
        let text = """
        <send_user_message_question_reply>
        [{"questionItemId": "[\\"request_user_input_async\\", \\"call_nmdty6sOUyZa37ajClNO2sul\\", 0]", "question": "Does the display and interaction of this async question round work as expected?", "answer": "As expected (from the steer write-back test of SlashVibe's external follower)"}]
        </send_user_message_question_reply>
        """
        let parsed = CodexAsyncQuestionParser.parseEnvelope(text)
        #expect(parsed?.count == 1)
        #expect(
            parsed?.first?.questionKey
                == "[\"request_user_input_async\", \"call_nmdty6sOUyZa37ajClNO2sul\", 0]"
        )
    }

    @Test
    func envelopeTextEscapesControlCharactersAndParsesBack() throws {
        // A multi-line / tab-containing answer pasted by the user: control characters must be escaped as JSON sequences (same shape as the desktop's
        // JSON.stringify); keeping them literal would make the payload invalid JSON — the desktop zod and
        // parseEnvelope both reject it, the answer reaches the model but the desktop banner does not clear.
        let text = CodexAsyncQuestionParser.envelopeText([
            .init(
                questionKey: "[\"request_user_input_async\",\"\(itemID)\",0]",
                question: "Question text",
                answer: "Line one\nLine two\tFootnote\u{01}"
            )
        ])
        #expect(text.contains("Line one\\nLine two\\tFootnote\\u0001"))

        // The escaped envelope must be valid JSON: our own parser must also read the multi-line answer back losslessly.
        let answers = [
            CodexAsyncQuestionParser.EnvelopeAnswer(
                questionKey: CodexAsyncQuestionParser.questionKey(messageItemID: itemID, index: 0),
                question: "Question text",
                answer: "Line one\nLine two"
            )
        ]
        let parsed = try #require(
            CodexAsyncQuestionParser.parseEnvelope(CodexAsyncQuestionParser.envelopeText(answers))
        )
        #expect(parsed == answers)
    }

    @Test(arguments: [
        "Plain user message, not an envelope",
        "<send_user_message_question_reply> prefix only",
        "<send_user_message_question_reply>[]{\"questionItemId\":\"x\",\"answer\":\"\"}</send_user_message_question_reply>",
    ])
    func parseEnvelopeRejectsNonEnvelopeText(text: String) {
        #expect(CodexAsyncQuestionParser.parseEnvelope(text) == nil)
    }
}
