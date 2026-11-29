import Foundation
import Testing
@testable import SlashVibeInfrastructure

/// `GrokBotCacheReader` / `GrokBotEntry` / `GrokBotTurnProjection`: use only a synthetic cache in a temp directory
/// (shape measured against Grok Bot 1.2.3), never touching real Grok Bot data.
@Suite struct GrokBotCacheReaderTests {

    private static let account = "sand.client.slice.account.test-user"

    // MARK: - Directory and roster

    @Test
    func missingDirectoryMeansSourceDisabledNotError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("grok-missing-\(UUID().uuidString)")
        #expect(try GrokBotCacheReader(root: root).read() == nil)
    }

    @Test
    func readsRosterAndTranscriptIndex() throws {
        let root = try Self.makeDir()
        try Self.writeBlob(root, key: "\(Self.account).roster.last-roster", version: 4, value: ["rows": [
            ["id": "b1", "name": "daily news", "updatedAt": 1_795_147_270_426, "lastActivityAt": 1_795_146_446_099,
             "hasUnread": true, "isRemovedFromSidebar": false],
            ["id": "b2", "name": "a, b", "updatedAt": 1_795_000_000_000],
            ["id": "b3", "name": "hidden", "isHiddenFromSidebar": true],
        ]])
        try Self.writeBlob(root, key: "\(Self.account).transcript.replicas.b1", version: 1, value: ["entries": []])
        try Data("not base32!".utf8).write(to: root.appendingPathComponent("zz!!.blob"))

        let snapshot = try #require(try GrokBotCacheReader(root: root).read())

        #expect(snapshot.roster.map(\.id) == ["b1", "b2", "b3"])
        #expect(snapshot.roster.map(\.isOffSidebar) == [false, false, true])
        #expect(snapshot.roster[0].lastActivityAt == Date(timeIntervalSince1970: 1_795_146_446.099))
        #expect(snapshot.roster[0].hasUnread)
        #expect(snapshot.roster[1].lastActivityAt == Date(timeIntervalSince1970: 1_795_000_000))
        #expect(Set(snapshot.transcripts.keys) == ["b1"])
    }

    @Test
    func malformedRosterFailsLoudly() throws {
        // Missing roster blob: contract error, not treated as an empty list.
        let missingRoot = try Self.makeDir()
        #expect(throws: GrokBotCacheError.formatMismatch("roster.last-roster missing")) {
            try GrokBotCacheReader(root: missingRoot).read()
        }

        // Schema drift (version number not 4): explicit failure, no guessing by the old shape.
        let versionRoot = try Self.makeDir()
        try Self.writeBlob(versionRoot, key: "\(Self.account).roster.last-roster", version: 5, value: ["rows": []])
        #expect(throws: GrokBotCacheError.formatMismatch("roster schemaVersion 5, expected 4")) {
            try GrokBotCacheReader(root: versionRoot).read()
        }

        // Missing rows field: likewise explicit failure.
        let rowsRoot = try Self.makeDir()
        try Self.writeBlob(rowsRoot, key: "\(Self.account).roster.last-roster", version: 4, value: ["unexpected": []])
        #expect(throws: GrokBotCacheError.formatMismatch("roster rows missing")) {
            try GrokBotCacheReader(root: rowsRoot).read()
        }
    }

    @Test
    func decodesBase32FileNames() {
        let key = "\(Self.account).roster.last-roster"
        #expect(GrokBotCacheReader.decodeKey(fileName: Self.blobName(key)) == key)
        #expect(GrokBotCacheReader.decodeKey(fileName: "onqw4zbomnwgszlooqxhg3djmnss45ljfvwgc6lpov2a.blob")
            == "sand.client.slice.ui-layout")
        #expect(GrokBotCacheReader.decodeKey(fileName: "1189.blob") == nil)
    }

    // MARK: - entries decoding

    @Test
    func decodesEveryKnownKind() throws {
        let root = try Self.makeDir()
        let url = try Self.writeBlob(root, key: "\(Self.account).transcript.replicas.b1", version: 1, value: ["entries": [
            Self.user("r1", seq: 1, text: "Look up the news"),
            Self.reply("r1", seq: 2, text: "**OK**"),
            ["kind": "send-message", "requestId": "r1", "seq": 3, "timestampMs": 1_000,
             "message": ["type": "secret-request", "secretRequest": ["label": "API key"]], "secretProvided": true],
            ["kind": "send-message", "requestId": "r1", "seq": 4,
             "message": ["type": "widget", "widget": ["prompt": "Pick one"]], "respondedValue": "A"],
            ["kind": "send-message", "requestId": "r1", "seq": 5,
             "message": ["type": "user-form", "formRequest": ["title": "Address"]], "formRequestId": "f1"],
            ["kind": "send-message", "requestId": "r1", "seq": 6,
             "message": ["type": "email-offer", "summary": "Send to boss"]],
            ["kind": "send-message", "requestId": "r1", "seq": 7, "message": ["type": "connector", "connector": "Gmail"]],
            ["kind": "send-message", "requestId": "r1", "seq": 8, "message": ["type": "attachment", "file_name": "a.pdf"]],
            ["kind": "user-attachment", "seq": 9, "file_name": "b.png"],
            ["kind": "notice", "seq": 10, "text": "Bot renamed"],
            ["kind": "event", "seq": 11, "event": ["type": "automation-changed"]],
            ["kind": "send-message", "seq": 12, "message": ["type": "future-thing"]],
        ]])

        let entries = try GrokBotCacheReader(root: root).entries(at: url)

        let meta1 = GrokBotEntry.Meta(requestID: "r1", seq: 1, at: Date(timeIntervalSince1970: 1))
        #expect(entries[0] == .userMessage(meta1, text: "Look up the news"))
        #expect(entries[1] == .botText(.init(requestID: "r1", seq: 2, at: Date(timeIntervalSince1970: 2)), text: "**OK**"))
        #expect(entries[2] == .botRequest(.init(requestID: "r1", seq: 3, at: Date(timeIntervalSince1970: 1)),
                                          kind: .secret, label: "API key", answered: true))
        #expect(entries[3] == .botRequest(.init(requestID: "r1", seq: 4, at: nil), kind: .widget, label: "Pick one", answered: true))
        #expect(entries[4] == .botRequest(.init(requestID: "r1", seq: 5, at: nil), kind: .userForm, label: "Address", answered: false))
        #expect(entries[5] == .botRequest(.init(requestID: "r1", seq: 6, at: nil), kind: .emailOffer, label: "Send to boss", answered: false))
        #expect(entries[6] == .botRequest(.init(requestID: "r1", seq: 7, at: nil), kind: .connector, label: "Gmail", answered: false))
        #expect(entries[7] == .attachment(.init(requestID: "r1", seq: 8, at: nil), role: .bot, fileName: "a.pdf"))
        #expect(entries[8] == .attachment(.init(requestID: nil, seq: 9, at: nil), role: .user, fileName: "b.png"))
        #expect(entries[9] == .notice(.init(requestID: nil, seq: 10, at: nil), text: "Bot renamed"))
        #expect(entries[10] == .unrecognized(.init(requestID: nil, seq: 11, at: nil), kind: "event"))
        #expect(entries[11] == .unrecognized(.init(requestID: nil, seq: 12, at: nil), kind: "send-message/future-thing"))
    }

    @Test
    func malformedEntryShapesFailLoudly() throws {
        // Missing kind: reading the whole transcript fails explicitly.
        let root = try Self.makeDir()
        let url = try Self.writeBlob(root, key: "\(Self.account).transcript.replicas.b1", version: 1,
                                     value: ["entries": [["seq": 1, "content": "hi"]]])
        #expect(throws: GrokBotCacheError.formatMismatch("transcript entry without kind")) {
            try GrokBotCacheReader(root: root).entries(at: url)
        }

        // send-message missing message.type: decoding fails explicitly.
        #expect(throws: GrokBotCacheError.formatMismatch("send-message without message.type")) {
            try GrokBotEntry.decode(["kind": "send-message", "seq": 1, "message": ["content": "x"]])
        }
    }

    // MARK: - Latest turn projection

    @Test
    func noUserMessageMeansNoTurn() throws {
        #expect(GrokBotTurnProjection.latestTurn(try Self.decode([Self.reply("r0", seq: 1)])) == nil)
    }

    @Test
    func unrepliedUserMessageIsWorking() throws {
        let turn = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([
            Self.user("r1", seq: 1), Self.reply("r1", seq: 2, text: "Old reply"), Self.user("r2", seq: 3, text: "Check again"),
        ])))
        #expect(turn.turnKey == "r2")
        #expect(turn.prompt == "Check again")
        #expect(turn.startedAt == Date(timeIntervalSince1970: 3))
        #expect(turn.latestReply == nil)
        #expect(turn.state == .working)
    }

    @Test
    func replyAfterUserMessageIsCompleted() throws {
        let turn = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([
            Self.user("r1", seq: 1), Self.reply("r1", seq: 2, text: "First part"), Self.reply("r1", seq: 3, text: "Final"),
            ["kind": "notice", "seq": 4, "text": "x"],
        ])))
        #expect(turn.latestReply == "Final")
        #expect(turn.lastActivityAt == Date(timeIntervalSince1970: 3))
        #expect(turn.state == .completed)
    }

    @Test
    func missingRequestIDFallsBackToSeq() throws {
        let turn = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([
            ["kind": "message", "role": "user", "content": "hi", "seq": 7],
        ])))
        #expect(turn.turnKey == "seq:7")
    }

    @Test
    func unansweredSecretNeedsInputEvenWhenFollowedByText() throws {
        let turn = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([
            Self.user("r1", seq: 1),
            ["kind": "send-message", "requestId": "r1", "seq": 2, "secretProvided": false,
             "message": ["type": "secret-request", "secretRequest": ["label": "API key"]]],
            Self.reply("r1", seq: 3, text: "Please fill in the key first"),
        ])))
        #expect(turn.state == .needsInput(kind: .secret, label: "API key"))
    }

    @Test
    func formNeedsInputOnlyWhenLastEntry() throws {
        let form: [String: Any] = ["kind": "send-message", "requestId": "r1", "seq": 2,
                                   "message": ["type": "user-form", "formRequest": ["title": "Address"]]]
        let pending = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([Self.user("r1", seq: 1), form])))
        #expect(pending.state == .needsInput(kind: .userForm, label: "Address"))

        let moved = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([
            Self.user("r1", seq: 1), form, Self.reply("r1", seq: 3),
        ])))
        #expect(moved.state == .completed)
    }

    @Test
    func connectorAloneIsCompletedNotWaiting() throws {
        let turn = try #require(GrokBotTurnProjection.latestTurn(try Self.decode([
            Self.user("r1", seq: 1),
            ["kind": "send-message", "requestId": "r1", "seq": 2, "message": ["type": "connector", "connector": "Gmail"]],
        ])))
        #expect(turn.state == .completed)
    }

    // MARK: - Jump deep link

    @Test
    func jumpLinkMatchesExplorationDeepLink() {
        #expect(GrokBotJumpLink.url(botID: "b1")?.absoluteString == "grokbot://app/v1/agent?id=b1")
        #expect(GrokBotJumpLink.url(botID: "a b&c")?.absoluteString == "grokbot://app/v1/agent?id=a%20b%26c")
        #expect(GrokBotJumpLink.url(botID: "") == nil)
    }

    // MARK: - Helpers

    private static func user(_ request: String, seq: Int, text: String = "hi") -> [String: Any] {
        ["kind": "message", "role": "user", "content": text, "requestId": request, "seq": seq, "timestampMs": seq * 1000]
    }

    private static func reply(_ request: String, seq: Int, text: String = "ok") -> [String: Any] {
        ["kind": "send-message", "requestId": request, "seq": seq, "timestampMs": seq * 1000,
         "message": ["type": "text", "content": text]]
    }

    private static func decode(_ raw: [[String: Any]]) throws -> [GrokBotEntry] {
        try raw.map { try GrokBotEntry.decode($0) }
    }

    private static func blobName(_ key: String) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var bits = 0, buffer = 0, out = ""
        for byte in Array(key.utf8) {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(buffer >> bits) & 31])
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out + ".blob"
    }

    @discardableResult
    private static func writeBlob(_ root: URL, key: String, version: Int, value: [String: Any]) throws -> URL {
        let url = root.appendingPathComponent(blobName(key))
        let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": version, "value": value])
        try data.write(to: url)
        return url
    }

    private static func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("grok-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
