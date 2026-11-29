import Darwin
import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

/// App-side behavior of the adapter protocol (docs/modules/VoiceInput/speech-adapter-protocol-v1.md):
/// use a fake adapter (`start.model` selects the behavior) over a real process and standard input/output.
@Suite("SpeechPluginSessionClient", .serialized)
struct SpeechPluginSessionClientTests {
    static let sampleRate = 16_000

    /// The fake adapter. `model` looks like `<mode>|<log path>`: the log records the process id.
    /// echo: each pause returns a final segment, and at finish the received configuration is summarized into the last final segment.
    private static let fakeAdapter = #"""
    #!/usr/bin/python3
    import json, os, sys
    def out(message):
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()
    start = json.loads(sys.stdin.readline())
    mode, log = start["model"].split("|")
    open(log, "w").write(str(os.getpid()))
    if mode == "noready":
        for _ in sys.stdin:
            pass
        sys.exit(0)
    out({"type": "ready"})
    if mode == "garbage":
        print("not json", flush=True)
    audio = 0
    pauses = 0
    context = []
    for line in sys.stdin:
        message = json.loads(line)
        kind = message["type"]
        if kind == "audio":
            audio += 1
            if mode.startswith("error:"):
                out({"type": "error", "code": mode[6:], "message": "fake"})
                sys.exit(1)
        elif kind == "pause":
            pauses += 1
            out({"type": "partial", "text": "…"})
            out({"type": "final", "text": "\u7B2C%d\u6BB5" % pauses})  # Chinese "segment N" text, kept so Chinese join rules apply
        elif kind == "context":
            context = message["lines"]
        elif kind == "finish":
            if mode == "exit":
                sys.stderr.write("boom\n")
                sys.exit(3)
            if mode == "echo":
                summary = "|".join([
                    str(start["version"]), str(start["sampleRate"]), start["encoding"], str(start["language"]),
                    ",".join(start["hotwords"]), os.environ.get("SLASHVIBE_API_KEY", ""),
                    os.environ.get("SLASHVIBE_ADAPTER_PROTOCOL", ""), str(start["contextPlanned"]),
                    ",".join(context), "audio" if audio > 0 else "no-audio", str(start.get("endpoint"))])
                out({"type": "final", "text": summary})
            out({"type": "done"})
            sys.exit(0)
    """#

    private static func adapter() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("slashvibe-adapter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("fake-adapter.py")
        try Data(fakeAdapter.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func logPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("slashvibe-adapter-\(UUID().uuidString).log").path
    }

    private static func starter(
        path: String,
        model: String = "",
        key: String? = nil,
        endpoint: String? = nil,
        launchError: SpeechPluginLaunchError? = nil,
        timeouts: SpeechPluginSessionClient.Timeouts = .production
    ) -> SpeechPluginSessionStarter {
        let launch = SpeechPluginLaunch(
            command: DevicePluginLaunchCommand(executableURL: URL(fileURLWithPath: path)),
            environment: key.map { ["SLASHVIBE_API_KEY": $0] } ?? [:],
            model: model.isEmpty ? nil : model,
            endpoint: endpoint)
        return SpeechPluginSessionStarter(
            pluginID: "test.adapter",
            launchSource: MockSpeechPluginLaunchSource(result: launchError.map { .failure($0) } ?? .success(launch)),
            note: { _, _ in },
            timeouts: timeouts
        )
    }

    static func request(language: String? = nil, hotWords: [String] = [], contextPlanned: Bool = false) -> SpeechSessionRequest {
        SpeechSessionRequest(model: "", sampleRate: sampleRate, language: language, hotWords: hotWords,
                             asrContextPlanned: contextPlanned)
    }

    /// A PCM built from a sine "voice" and digital silence.
    static func pcm(_ parts: [(seconds: Double, speech: Bool)]) -> Data {
        var data = Data()
        var phase = 0.0
        for part in parts {
            let count = Int(part.seconds * Double(sampleRate))
            for _ in 0..<count {
                let value: Int16 = part.speech ? Int16(8_000 * sin(phase)) : 0
                phase += 2 * .pi * 220 / Double(sampleRate)
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
        }
        return data
    }

    private static func send(_ client: any SpeechSessionClient, pcm: Data) async throws {
        let chunk = sampleRate / 50 * 2
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + chunk, pcm.count)
            try await client.send(pcm: pcm.subdata(in: offset..<end))
            offset = end
        }
    }

    private static func collect(_ client: any SpeechSessionClient) async -> [SpeechEvent] {
        var events: [SpeechEvent] = []
        for await event in client.events {
            events.append(event)
            if case .error = event { break }
        }
        await client.close()
        return events
    }

    /// A `pause` at a pause point makes the adapter deliver a segment first; segments are joined directly by Chinese rules; start, environment variables, and context all arrive.
    @Test
    func streamsAudioAndJoinsFinalsAtDone() async throws {
        let adapter = try Self.adapter()
        let client = try await Self.starter(path: adapter.path, model: "echo|\(Self.logPath())",
                                            key: "k1", endpoint: "https://asr.example")
            // Chinese hot words, context lines and final text: functional input for the Chinese join rules.
            .start(Self.request(language: "zh-CN", hotWords: ["\u{659C}\u{6760}", "Vibe"], contextPlanned: true), handshakeTimeout: .seconds(10))

        try await client.sendASRContext(lines: ["\u{884C}\u{4E00}", "\u{884C}\u{4E8C}"])
        try await Self.send(client, pcm: Self.pcm([(4.5, true), (1.0, false), (2.0, true)]))
        try await client.finalize()
        let events = await Self.collect(client)

        #expect(events == [
            .final(text: "\u{7B2C}1\u{6BB5}1|16000|pcm_s16le|zh|\u{659C}\u{6760},Vibe|k1|1|True|\u{884C}\u{4E00},\u{884C}\u{4E8C}|audio|https://asr.example", secondPass: nil),
            .utteranceEnded,
            .closed,
        ])
    }

    @Test(arguments: [
        ("unauthorized", SpeechPluginErrorCode.unauthorized),
        ("quota", SpeechPluginErrorCode.quotaExceeded),
        ("unreachable", SpeechPluginErrorCode.unreachable),
        ("network", SpeechPluginErrorCode.networkUnavailable),
        ("not-configured", SpeechPluginErrorCode.notConfigured),
        ("something-new", SpeechPluginErrorCode.commandFailed),
    ])
    func adapterErrorCodesMapToAppErrors(adapterCode: String, appCode: String) async throws {
        let adapter = try Self.adapter()
        let client = try await Self.starter(path: adapter.path, model: "error:\(adapterCode)|\(Self.logPath())")
            .start(Self.request(), handshakeTimeout: .seconds(10))

        try await Self.send(client, pcm: Self.pcm([(0.5, true)]))
        let events = await Self.collect(client)

        guard case .error(let code, _, true)? = events.last else {
            Issue.record("expected fatal error, got \(events)")
            return
        }
        #expect(code == appCode)
    }

    /// Exiting without replying `done`, and output that is not a protocol message: both count as adapter failure.
    @Test(arguments: ["exit", "garbage"])
    func brokenAdapterIsCommandFailure(mode: String) async throws {
        let adapter = try Self.adapter()
        let client = try await Self.starter(path: adapter.path, model: "\(mode)|\(Self.logPath())")
            .start(Self.request(), handshakeTimeout: .seconds(10))

        try await Self.send(client, pcm: Self.pcm([(0.5, true)]))
        try await client.finalize()
        let events = await Self.collect(client)

        guard case .error(let code, _, true)? = events.last else {
            Issue.record("expected fatal error, got \(events)")
            return
        }
        #expect(code == SpeechPluginErrorCode.commandFailed)
    }

    @Test
    func missingReadyIsUnreachable() async throws {
        let adapter = try Self.adapter()
        let timeouts = SpeechPluginSessionClient.Timeouts(ready: .milliseconds(500), done: .seconds(5), terminationGrace: .milliseconds(200))
        let client = try await Self.starter(path: adapter.path, model: "noready|\(Self.logPath())", timeouts: timeouts)
            .start(Self.request(), handshakeTimeout: .seconds(10))

        let events = await Self.collect(client)

        guard case .error(let code, _, true)? = events.last else {
            Issue.record("expected fatal error, got \(events)")
            return
        }
        #expect(code == SpeechPluginErrorCode.unreachable)
    }

    /// On cancel the adapter process is always ended (it exits by itself after standard input is closed, or is killed with SIGTERM / SIGKILL in escalation).
    @Test
    func closeEndsTheAdapterProcess() async throws {
        let adapter = try Self.adapter()
        let log = Self.logPath()
        let timeouts = SpeechPluginSessionClient.Timeouts(ready: .seconds(30), done: .seconds(30), terminationGrace: .milliseconds(200))
        let client = try await Self.starter(path: adapter.path, model: "noready|\(log)", timeouts: timeouts)
            .start(Self.request(), handshakeTimeout: .seconds(10))

        var pid: pid_t?
        for _ in 0..<200 where pid == nil {
            pid = (try? String(contentsOfFile: log, encoding: .utf8)).flatMap { pid_t($0) }
            if pid == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let adapterPID = try #require(pid)
        await client.close()

        var alive = true
        for _ in 0..<200 where alive {
            alive = kill(adapterPID, 0) == 0
            if alive { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(!alive)
    }

    /// Problems that can be determined at press time are reported at startup: plugin disabled, configuration unreadable, engine not ready, entry not executable.
    @Test(arguments: [
        (SpeechPluginLaunchError.disabled, SpeechPluginErrorCode.pluginUnavailable),
        (.notInstalled, SpeechPluginErrorCode.pluginUnavailable),
        (.configUnreadable, SpeechPluginErrorCode.apiKeyUnreadable),
        (.engineNotReady(.notFound(requirement: DevicePluginEngineRequirement(kind: .python))), SpeechPluginErrorCode.commandUnavailable),
    ])
    func startRejectsWhatTheUserMustFix(error: SpeechPluginLaunchError, appCode: String) async throws {
        let adapter = try Self.adapter()
        await Self.expectStartCode(appCode) {
            _ = try await Self.starter(path: adapter.path, launchError: error).start(Self.request(), handshakeTimeout: .seconds(1))
        }
    }

    @Test
    func missingEntryIsCommandUnavailable() async {
        await Self.expectStartCode(SpeechPluginErrorCode.commandUnavailable) {
            _ = try await Self.starter(path: "/nonexistent/slashvibe-adapter").start(Self.request(), handshakeTimeout: .seconds(1))
        }
    }

    private static func expectStartCode(_ expected: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected start to fail with \(expected)")
        } catch SpeechSessionStartError.server(let code, _) {
            #expect(code == expected)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }
}

@Suite("SpeechPauseSegmenter")
struct SpeechPauseSegmenterTests {
    private func cuts(_ parts: [(seconds: Double, speech: Bool)]) -> Int {
        var segmenter = SpeechPauseSegmenter(sampleRate: 16_000)
        let pcm = SpeechPluginSessionClientTests.pcm(parts)
        var cuts = 0
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + 3_200, pcm.count)
            cuts += segmenter.append(pcm.subdata(in: offset..<end))
            offset = end
        }
        return cuts
    }

    @Test
    func cutsOnlyAfterLongEnoughSpeechAndPause() {
        // A pause shorter than the threshold does not cut
        #expect(cuts([(4.5, true), (0.4, false), (2.0, true)]) == 0)
        // A segment too short does not cut
        #expect(cuts([(2.0, true), (1.0, false), (2.0, true)]) == 0)
        // Only a pause long enough + long enough in time cuts, one cut point per inter-sentence pause
        #expect(cuts([(4.5, true), (1.0, false), (2.0, true)]) == 1)
        #expect(cuts([(4.5, true), (1.0, false), (5.0, true), (1.0, false), (1.0, true)]) == 2)
    }
}
