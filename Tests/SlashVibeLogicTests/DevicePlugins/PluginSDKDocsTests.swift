import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

// Pinning of the author-facing English docs: the marked examples in sdk/docs must be accepted by the host's real codec, reader and decoder.
// sdk/docs/protocol.md is the complete author-facing English reference of the PluginLink contract, and the authority is still
// docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md; the two are aligned here:
// if a doc example cannot be decoded, or the codec and the doc's op catalog disagree, the test fails.
// The component tree of `json plugin-view` goes through the real decoder, and `json plugin-manifest(-invalid)` goes through the real manifest reader;
// the icon names listed in display.md must match the App's asset catalog (the renderer builds names as `V2` + capitalized first letter).
@Suite
struct PluginSDKDocsTests {
    enum Direction: Hashable {
        case pluginToHost
        case hostToPlugin
    }

    /// All ops and directions, corresponding to the Direction line of each op section in sdk/docs/protocol.md.
    /// When the codec adds an op this must be updated in sync, otherwise documentedOpsMatchCodec fails.
    private static let catalogue: [String: Direction] = [
        "hello": .pluginToHost,
        "ready": .pluginToHost,
        "pong": .pluginToHost,
        "displayStart": .pluginToHost,
        "displayStop": .pluginToHost,
        "micSubscribe": .pluginToHost,
        "micUnsubscribe": .pluginToHost,
        "pagePost": .pluginToHost,
        "badge": .pluginToHost,
        "displayView": .pluginToHost,
        "helloAck": .hostToPlugin,
        "error": .hostToPlugin,
        "shutdown": .hostToPlugin,
        "ping": .hostToPlugin,
        "displayAvailable": .hostToPlugin,
        "displayStartDenied": .hostToPlugin,
        "displayStarted": .hostToPlugin,
        "displayStopped": .hostToPlugin,
        "displayFrameRejected": .hostToPlugin,
        "joystickState": .hostToPlugin,
        "keyState": .hostToPlugin,
        "micSubscribed": .hostToPlugin,
        "micSubscribeDenied": .hostToPlugin,
        "micStopped": .hostToPlugin,
        "pageMessage": .hostToPlugin,
        "languageChanged": .hostToPlugin,
    ]

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    // MARK: - Example extraction

    /// A Markdown fenced code block. The marker is written in the second word after the language:
    /// `json plugin-link:<op>`, `text plugin-link-flow`, `text plugin-link-binary:<hex>`.
    struct Block {
        let location: String
        let language: String?
        let tag: String?
        let body: [String]
    }

    private struct Message {
        let location: String
        let op: String
        let json: String
    }

    private struct FlowLine {
        let location: String
        let direction: Direction
        let op: String
        let json: String
    }

    private static func blocks() throws -> [Block] {
        let docs = repoRoot.appendingPathComponent("sdk/docs", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try files.flatMap { file -> [Block] in
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            var blocks: [Block] = []
            var index = 0
            while index < lines.count {
                guard lines[index].hasPrefix("```") else {
                    index += 1
                    continue
                }
                let opening = index
                let info = lines[index].dropFirst(3).split(separator: " ").map(String.init)
                var body: [String] = []
                index += 1
                while index < lines.count, !lines[index].hasPrefix("```") {
                    body.append(lines[index])
                    index += 1
                }
                blocks.append(Block(
                    location: "sdk/docs/\(file.lastPathComponent):\(opening + 1)",
                    language: info.first,
                    tag: info.dropFirst().first,
                    body: body))
                index += 1
            }
            return blocks
        }
    }

    /// Code blocks marked `tag` or `tag:<argument>`; `argument` is returned with the block.
    private static func tagged(_ tag: String) throws -> [(argument: String?, block: Block)] {
        try blocks().compactMap { block in
            guard let actual = block.tag else { return nil }
            if actual == tag { return (nil, block) }
            guard actual.hasPrefix("\(tag):") else { return nil }
            return (String(actual.dropFirst(tag.count + 1)), block)
        }
    }

    /// `json plugin-link:<op>`: a single-message example.
    private static func protocolExamples() throws -> [Message] {
        try tagged("plugin-link").compactMap { argument, block in
            guard let argument, block.language == "json" else { return nil }
            return Message(location: block.location, op: argument, json: block.body.joined(separator: "\n"))
        }
    }

    /// `text plugin-link-flow`: one message per line, `-> ` plugin → host, `<- ` host → plugin.
    private static func flowLines() throws -> [FlowLine] {
        try tagged("plugin-link-flow").flatMap { _, block in
            block.body.enumerated().compactMap { offset, line -> FlowLine? in
                let direction: Direction
                let payload: Substring
                if line.hasPrefix("-> ") {
                    direction = .pluginToHost
                    payload = line.dropFirst(3)
                } else if line.hasPrefix("<- ") {
                    direction = .hostToPlugin
                    payload = line.dropFirst(3)
                } else {
                    return nil
                }
                let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
                guard let op = object?["op"] as? String else { return nil }
                return FlowLine(
                    location: "\(block.location):\(offset + 1)", direction: direction, op: op, json: String(payload))
            }
        }
    }

    private static func decode(_ json: String) -> Result<PluginLinkMessage, any Error> {
        do {
            return .success(try JSONDecoder().decode(PluginLinkMessage.self, from: Data(json.utf8)))
        } catch {
            return .failure(error)
        }
    }

    /// The ops registered in the codec source: the `Op` enum in `PluginLinkMessage.swift`.
    private static func codecOps() throws -> Set<String> {
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/SlashVibeDeviceProtocols/DevicePlugins/PluginLinkMessage.swift"),
            encoding: .utf8)
        guard let start = source.range(of: "private enum Op {"),
              let end = source[start.upperBound...].firstIndex(of: "}") else {
            Issue.record("Op enum not found in PluginLinkMessage.swift")
            return []
        }
        return Set(source[start.upperBound..<end].matches(of: /static let \w+ = "([A-Za-z]+)"/).map { String($0.output.1) })
    }

    // MARK: - Cases

    @Test
    func protocolExamplesDecodeWithHostCodec() throws {
        let examples = try Self.protocolExamples()
        #expect(!examples.isEmpty)
        for example in examples {
            switch Self.decode(example.json) {
            case .failure(let error):
                Issue.record("\(example.location): example cannot be decoded by the codec: \(error)")
            case .success(let message):
                let encoded = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
                #expect(encoded.contains("\"op\":\"\(example.op)\""), "\(example.location): the marked op is \(example.op)")
            }
        }
    }

    @Test
    func flowLinesDecodeAndMatchDocumentedDirection() throws {
        let lines = try Self.flowLines()
        #expect(!lines.isEmpty)
        for line in lines {
            if case .failure(let error) = Self.decode(line.json) {
                Issue.record("\(line.location): flow example cannot be decoded by the codec: \(error)")
            }
            #expect(Self.catalogue[line.op] == line.direction, "\(line.location): \(line.op) direction")
        }
    }

    @Test
    func documentedOpsMatchCodec() throws {
        let documented = Set(try Self.protocolExamples().map(\.op) + Self.flowLines().map(\.op))
        let expected = Set(Self.catalogue.keys)
        let codec = try Self.codecOps()
        #expect(documented == expected)
        #expect(codec == expected)
    }

    @Test
    func binaryExamplesStartWithCodecOpByte() throws {
        let examples = try Self.tagged("plugin-link-binary")
        #expect(!examples.isEmpty)
        let codecBytes: Set<UInt8> = [
            PluginLinkBinaryOp.displayFrame, PluginLinkBinaryOp.micAudioFrame, PluginLinkBinaryOp.speakerPCM,
        ]
        for (argument, block) in examples {
            let expected = argument.flatMap { UInt8($0, radix: 16) }
            let first = block.body.first?.split(separator: " ").first.flatMap { UInt8($0, radix: 16) }
            #expect(first == expected, "\(block.location): first byte of the binary frame")
            #expect(expected.map(codecBytes.contains) == true, "\(block.location): 0x\(argument ?? "") is not a binary op registered by the codec")
        }
    }

    // MARK: - manifest and component-tree examples

    private static func jsonBlocks(_ tag: String) throws -> [(location: String, json: String)] {
        try tagged(tag).compactMap { _, block in
            guard block.language == "json" else { return nil }
            return (block.location, block.body.joined(separator: "\n"))
        }
    }

    /// Puts a manifest into a temporary directory and hands it to the host's reader.
    private static func readManifest(_ json: String) -> DevicePluginScanOutcome {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-sdk-docs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: directory.appendingPathComponent("manifest.json"))
        } catch {
            Issue.record("Cannot write the example manifest: \(error)")
        }
        return DevicePluginManifestReader.outcome(for: directory)
    }

    @Test
    func manifestExamplesAreJudgedByTheHostReader() throws {
        let valid = try Self.jsonBlocks("plugin-manifest")
        #expect(!valid.isEmpty)
        for example in valid {
            if case .failed(_, let error) = Self.readManifest(example.json) {
                Issue.record("\(example.location): the host manifest reader rejected this example: \(error)")
            }
        }
        let invalid = try Self.jsonBlocks("plugin-manifest-invalid")
        #expect(!invalid.isEmpty)
        for example in invalid {
            if case .loaded = Self.readManifest(example.json) {
                Issue.record("\(example.location): the example is marked invalid, but the host manifest reader accepted it")
            }
        }
    }

    @Test
    func viewExamplesDecodeWithTheHostDecoder() throws {
        let examples = try Self.tagged("plugin-view")
        #expect(!examples.isEmpty)
        for (_, block) in examples {
            let tree = block.body.joined(separator: "\n")
            let message = try JSONDecoder().decode(PluginLinkMessage.self, from: Data("{\"op\":\"displayView\",\"tree\":\(tree)}".utf8))
            guard case .displayView(let payload) = message else { continue }
            do {
                _ = try DevicePluginViewParser.view(from: payload.tree)
            } catch {
                Issue.record("\(block.location): the host rejected this example component tree: \(error)")
            }
        }
    }

    /// Icon names wrapped in backticks in the `sdk/docs/display.md` §3.4 section.
    private static func documentedIconNames() throws -> [String] {
        let page = repoRoot.appendingPathComponent("sdk/docs/display.md")
        let lines = try String(contentsOf: page, encoding: .utf8).components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("These names exist today:") }) else { return [] }
        var names: [String] = []
        for line in lines[start...] {
            if line.isEmpty { break }
            names += line.matches(of: #/`([a-z][A-Za-z0-9]*)`/#).map { String($0.output.1) }
        }
        return names
    }

    @Test
    func documentedIconNamesExistInTheApp() throws {
        let names = try Self.documentedIconNames()
        #expect(!names.isEmpty)
        // The asset catalog is nested by group, so an icon is not necessarily at the top level.
        let catalog = Self.repoRoot.appendingPathComponent("Sources/SlashVibeApp/Resources/Assets.xcassets", isDirectory: true)
        let imagesets = (FileManager.default.enumerator(at: catalog, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .map(\.lastPathComponent)
        for name in names {
            let asset = "V2" + name.prefix(1).uppercased() + name.dropFirst()
            let exists = imagesets.contains("\(asset).imageset")
            #expect(exists, "Icon \(name) listed in display.md: not in the App asset catalog as \(asset)")
        }
    }

    /// Backtick words in the first column of the reason table of a protocol.md section (skipping the `reason` row in the field table).
    private static func documentedReasons(in section: String) throws -> Set<String> {
        let page = repoRoot.appendingPathComponent("sdk/docs/protocol.md")
        let lines = try String(contentsOf: page, encoding: .utf8).components(separatedBy: "\n")
        guard let start = lines.firstIndex(of: section) else { return [] }
        var names = Set<String>()
        for line in lines[(start + 1)...] {
            if line.hasPrefix("#### ") { break }
            guard let match = line.firstMatch(of: #/^\| `([A-Za-z]+)` \|/#) else { continue }
            let name = String(match.output.1)
            if name != "reason" { names.insert(name) }
        }
        return names
    }

    /// The reason tables of displayStartDenied / displayStopped / micSubscribeDenied / micStopped in protocol.md
    /// match the host Domain closed enums (rawValue is the wire string): the two display tables each equal the full set of the corresponding enum;
    /// the two mic tables are each a subset of DeviceMicReason, and together equal the full set. If the host adds a case and the doc does not follow, or the doc writes a value
    /// the host does not have, this fails.
    @Test
    func documentedReasonTablesMatchTheHostClosedSets() throws {
        let deniedHost = Set(DevicePluginDisplayStartDeniedReason.allCases.map(\.rawValue))
        let deniedDoc = try Self.documentedReasons(in: "#### `displayStartDenied`")
        #expect(deniedDoc == deniedHost, "displayStartDenied: doc \(deniedDoc.sorted()), host \(deniedHost.sorted())")
        let stoppedHost = Set(DevicePluginDisplayStoppedReason.allCases.map(\.rawValue))
        let stoppedDoc = try Self.documentedReasons(in: "#### `displayStopped`")
        #expect(stoppedDoc == stoppedHost, "displayStopped: doc \(stoppedDoc.sorted()), host \(stoppedHost.sorted())")

        let micHost = Set(DeviceMicReason.allCases.map(\.rawValue))
        let micDeniedDoc = try Self.documentedReasons(in: "#### `micSubscribeDenied`")
        let micStoppedDoc = try Self.documentedReasons(in: "#### `micStopped`")
        let micDoc = micDeniedDoc.union(micStoppedDoc)
        #expect(micDoc == micHost, "mic: doc \(micDoc.sorted()), host \(micHost.sorted())")
    }
}
