import Darwin
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeApplication
@testable import SlashVibeApp
@testable import SlashVibeInfrastructure
import Testing

@Suite(.serialized)
struct AgentHookBridgeRelayTests {
    @Test(arguments: [false, true])
    func relayCaptureTimeStaysWithinInvocationWindow(statusLine: Bool) async throws {
        let directory = URL(fileURLWithPath: "/tmp/sv-time-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketURL = directory.appendingPathComponent("claude.sock")
        let transport = HookTransport(sockets: [.claudeCode: socketURL])
        await transport.activate()
        defer { Task { await transport.shutdown() } }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: socketURL.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: socketURL.path))

        let process = Process()
        process.executableURL = helperURL()
        process.arguments = ["--source", "claude", "--socket-path", socketURL.path]
            + (statusLine ? ["--statusline"] : [])
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let sentAt = Date()
        try stdin.fileHandleForWriting.write(contentsOf: Data("{\"session_id\":\"timing\"}".utf8))
        try stdin.fileHandleForWriting.close()
        let (_, frame) = try #require(await nextHookFrame(from: transport.frames))
        // capturedAt is generated after reading stdin; millisecond encoding allows quantization error under 1 ms.
        // Truncating to whole seconds would make this time appear to occur before this input was sent.
        #expect(frame.context.capturedAt.timeIntervalSince(sentAt) > -0.001)
        #expect(frame.context.capturedAt.timeIntervalSince(frame.observedAt) < 0.001)
        try await waitForProcessExit(process)
        #expect(process.terminationStatus == EXIT_SUCCESS)
    }

    @Test
    func statusLineFlowsThroughQuotaSourceAndResumesWithoutLosingOriginalOutput() async throws {
        let directory = URL(fileURLWithPath: "/tmp/sv-sl-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Verifies that the install command escapes paths with spaces and single quotes, and that the deployed helper can run standalone.
        let deployed = directory.appendingPathComponent("User's relay")
        try FileManager.default.copyItem(at: helperURL(), to: deployed)
        let socketURL = directory.appendingPathComponent("quota.sock")
        let source = ClaudeStatusLineQuotaSource(transport: HookTransport(sockets: [.claudeCode: socketURL]))
        let coordinator = AgentQuotaCoordinator(sources: [source])
        await coordinator.activate()
        defer { Task { await source.shutdown(); await coordinator.shutdown() } }

        let original = Data("{\"statusLine\":{\"type\":\"command\",\"command\":\"/bin/cat\"}}".utf8)
        let installed = try ClaudeStatusLineConfig.install(
            existingData: original, relayPath: deployed.path, socketPath: socketURL.path
        )
        let root = try #require(JSONSerialization.jsonObject(with: installed) as? [String: Any])
        let status = try #require(root["statusLine"] as? [String: Any])
        let command = try #require(status["command"] as? String)

        for used in [23, 48] {
            await source.activate()
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: socketURL.path) {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(FileManager.default.fileExists(atPath: socketURL.path))
            let reset = Date().addingTimeInterval(600).timeIntervalSince1970
            let input = Data("{\"session_id\":\"s1\",\"rate_limits\":{\"five_hour\":{\"used_percentage\":\(used),\"resets_at\":\(reset)}},\"cwd\":\"/private/example\"}\n\n".utf8)
            let output = try await runStatusLine(command, input: input)
            #expect(output.exitCode == 0)
            #expect(output.stdout == input)
            #expect(output.stderr.isEmpty)
            for _ in 0..<100 {
                if await coordinator.currentSnapshotMap()["claude-code"]?.primary?.usedPercent == Double(used) { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let snapshot = await coordinator.currentSnapshotMap()["claude-code"]
            #expect(snapshot?.primary?.usedPercent == Double(used))
            await source.deactivate()
            #expect(!FileManager.default.fileExists(atPath: socketURL.path))
        }
        await source.shutdown()
        await coordinator.shutdown()
    }

    @Test
    func statusLineStillRunsOriginalCommandWithoutAppOrValidUsage() async throws {
        let original = Data("{\"statusLine\":{\"type\":\"command\",\"command\":\"cat; printf 'original stderr' >&2; exit 7\"}}".utf8)
        let installed = try ClaudeStatusLineConfig.install(
            existingData: original, relayPath: helperURL().path, socketPath: "/tmp/sv-absent-\(UUID().uuidString).sock"
        )
        let root = try #require(JSONSerialization.jsonObject(with: installed) as? [String: Any])
        let status = try #require(root["statusLine"] as? [String: Any])
        let command = try #require(status["command"] as? String)
        let input = Data("unrecognized input\n\n".utf8)
        let result = try await runStatusLine(command, input: input)
        #expect(result.stdout == input)
        #expect(result.stderrString == "original stderr")
        #expect(result.exitCode == 7)
    }

    struct QuestionWritebackRow: CustomTestStringConvertible, Sendable {
        let name: String
        let stdin: String
        let wire: String
        let expectedQuestion: String
        let expectedAnswers: [String: String]

        var testDescription: String { name }
    }

    @Test(arguments: [
        QuestionWritebackRow(
            name: "single choice",
            stdin: """
            {"session_id":"session-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest",\
            "tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Pick one",\
            "header":"Choice","options":[{"label":"Alpha","description":"A"}],"multiSelect":false}]}}
            """,
            wire: """
            {"kind":"question","answers":[{"questionKey":"Pick one",\
            "value":{"type":"singleChoice","optionKey":"Alpha","freeformText":null}}]}
            """,
            expectedQuestion: "Pick one",
            expectedAnswers: ["Pick one": "Alpha"]),
        QuestionWritebackRow(
            name: "multi select keeps chosen options alongside the freeform text",
            stdin: """
            {"session_id":"session-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest",\
            "tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Pick many",\
            "header":"Choice","options":[{"label":"Alpha","description":"A"},{"label":"Gamma","description":"G"}],\
            "multiSelect":true}]}}
            """,
            wire: """
            {"kind":"question","answers":[{"questionKey":"Pick many",\
            "value":{"type":"multipleChoice","optionKeys":["Alpha","Gamma"],"freeformText":"custom text"}}]}
            """,
            expectedQuestion: "Pick many",
            expectedAnswers: ["Pick many": "Alpha, Gamma, custom text"]),
    ])
    func claudeQuestionWritebackEchoesOriginalToolInput(row: QuestionWritebackRow) async throws {
        let root = try await runBlockingRelay(
            product: .claudeCode,
            stdin: Data(row.stdin.utf8), wire: Data(row.wire.utf8))
        let hookOutput = try #require(root["hookSpecificOutput"] as? [String: Any])
        let decision = try #require(hookOutput["decision"] as? [String: Any])
        let updatedInput = try #require(decision["updatedInput"] as? [String: Any])
        let questions = try #require(updatedInput["questions"] as? [[String: Any]])
        let answers = try #require(updatedInput["answers"] as? [String: String])

        #expect(questions.first?["question"] as? String == row.expectedQuestion)
        #expect(answers == row.expectedAnswers)
    }

    struct ApprovalWritebackRow: CustomTestStringConvertible, Sendable {
        let decision: String
        let expectedBehavior: String
        let expectsMessage: Bool

        var testDescription: String { decision }
    }

    @Test(arguments: [
        ApprovalWritebackRow(decision: "approve", expectedBehavior: "allow", expectsMessage: false),
        ApprovalWritebackRow(decision: "deny", expectedBehavior: "deny", expectsMessage: true),
    ])
    func claudeApprovalWritebackEmitsDecisionBehavior(row: ApprovalWritebackRow) async throws {
        let stdin = Data("""
        {"session_id":"session-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest",\
        "tool_name":"Bash","tool_input":{"command":"echo hi"}}
        """.utf8)
        let wire = Data("""
        {"kind":"approval","decision":"\(row.decision)"}
        """.utf8)
        let root = try await runBlockingRelay(product: .claudeCode, stdin: stdin, wire: wire)

        let hookOutput = try #require(root["hookSpecificOutput"] as? [String: Any])
        #expect(hookOutput["hookEventName"] as? String == "PermissionRequest")
        // PermissionRequest only honors decision.behavior; permissionDecision is a PreToolUse field and is ignored.
        let decision = try #require(hookOutput["decision"] as? [String: Any])
        #expect(decision["behavior"] as? String == row.expectedBehavior)
        if row.expectsMessage {
            let message = try #require(decision["message"] as? String)
            #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        #expect(hookOutput["permissionDecision"] == nil)
    }

    @Test(arguments: AgentProduct.allCases)
    func relayAnswersInTheHookLanguageOfEveryAgentWithHooks(product: AgentProduct) async throws {
        // The hook configuration starts the relay with the agent's provider string (`AgentProduct.hookSpec`). A source the relay
        // cannot translate is refused before it connects, and every hook of that agent ends with an error
        // (design/data-plane.md "Where an agent is registered"). An agent without hooks starts no relay.
        guard product.hookSpec != nil else { return }
        let stdin = Data("""
        {"session_id":"session-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest",\
        "tool_name":"Bash","tool_input":{"command":"echo hi"}}
        """.utf8)
        let wire = Data(#"{"kind":"approval","decision":"approve"}"#.utf8)

        let reply = try await runBlockingRelay(product: product, stdin: stdin, wire: wire)

        #expect(reply.isEmpty == false)
    }

    @Test
    func relayRefusesASourceItCannotTranslateBeforeItConnects() async throws {
        // A source the relay cannot translate is refused before it connects: the socket receives no frame, and the provider
        // reads the reason on stderr.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-relay-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let socketURL = directory.appendingPathComponent("relay.sock")
        let transport = HookTransport(sockets: [.claudeCode: socketURL])
        await transport.activate()
        defer { Task { await transport.shutdown() } }

        for _ in 0..<40 where !FileManager.default.fileExists(atPath: socketURL.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(FileManager.default.fileExists(atPath: socketURL.path))

        let relay = try startRelay(source: "grok", socketURL: socketURL)
        defer { if relay.process.isRunning { relay.process.terminate() } }
        // The relay refuses before it reads stdin, so its end of the pipe can be closed by the time the payload is written.
        try? relay.input.fileHandleForWriting.write(contentsOf: Data("""
        {"session_id":"session-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest",\
        "tool_name":"Bash","tool_input":{"command":"echo hi"}}
        """.utf8))
        try? relay.input.fileHandleForWriting.close()
        try await waitForProcessExit(relay.process)

        #expect(relay.process.terminationStatus == 1)
        #expect(relay.output.fileHandleForReading.readDataToEndOfFile().isEmpty)
        let stderr = relay.error.fileHandleForReading.readDataToEndOfFile()
        #expect(String(data: stderr, encoding: .utf8)?.contains(#"unknown --source "grok""#) == true)
        let frame = try? await nextHookFrame(from: await transport.frames, timeout: .milliseconds(300))
        #expect(frame == nil)
    }

    // MARK: - Plan approval writeback (translation of ExitPlanMode's four options)

    /// Run one blocking relay of an agent: stdin goes to the helper as is, the wire acts as the socket response, and the parsed
    /// hook stdout root is returned. Covers the write-back branch of RelayResponseSerializer.
    private func runBlockingRelay(
        product: AgentProduct, stdin: Data, wire: Data
    ) async throws -> [String: Any] {
        let spec = try #require(product.hookSpec)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-relay-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let socketURL = directory.appendingPathComponent("relay.sock")
        let transport = HookTransport(sockets: [product: socketURL])
        await transport.activate()
        defer { Task { await transport.shutdown() } }

        for _ in 0..<40 where !FileManager.default.fileExists(atPath: socketURL.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(FileManager.default.fileExists(atPath: socketURL.path))

        let relay = try startRelay(source: spec.provider, socketURL: socketURL)
        defer { if relay.process.isRunning { relay.process.terminate() } }
        relay.input.fileHandleForWriting.write(stdin)
        try relay.input.fileHandleForWriting.close()

        let frameStream = await transport.frames
        let (connectionID, _) = try #require(await nextHookFrame(from: frameStream))
        #expect(await transport.sendResponse(wire, on: connectionID))
        try await waitForProcessExit(relay.process)

        let stdout = relay.output.fileHandleForReading.readDataToEndOfFile()
        let stderr = relay.error.fileHandleForReading.readDataToEndOfFile()
        #expect(relay.process.terminationStatus == EXIT_SUCCESS)
        #expect(stderr.isEmpty)
        return try #require(
            JSONSerialization.jsonObject(with: stdout) as? [String: Any]
        )
    }

    /// Starts the relay in blocking mode with a source string. The caller writes the payload into `input` and closes it.
    private func startRelay(source: String, socketURL: URL) throws -> (
        process: Process, input: Pipe, output: Pipe, error: Pipe
    ) {
        let process = Process()
        process.executableURL = helperURL()
        process.arguments = [
            "--source", source,
            "--socket-path", socketURL.path,
            "--blocking",
        ]
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        try process.run()
        return (process, input, output, error)
    }

    enum PlanApprovalExpectation: Sendable {
        case allow(mode: String)
        case denied(message: String)
        case rejected
    }

    struct PlanApprovalRow: CustomTestStringConvertible, Sendable {
        let responseOptionKey: String
        let feedback: String?
        let expectation: PlanApprovalExpectation

        var testDescription: String { responseOptionKey }
    }

    @Test(arguments: [
        PlanApprovalRow(responseOptionKey: "auto", feedback: nil, expectation: .allow(mode: "auto")),
        PlanApprovalRow(responseOptionKey: "manual", feedback: nil, expectation: .allow(mode: "default")),
        PlanApprovalRow(responseOptionKey: "revise", feedback: "add unit tests",
                        expectation: .denied(message: "add unit tests")),
        PlanApprovalRow(responseOptionKey: "reject", feedback: nil, expectation: .rejected),
    ])
    func claudePlanApprovalWritebackTranslatesEachOption(row: PlanApprovalRow) async throws {
        let plan = "# plan"
        let stdin = Data("""
        {"session_id":"session-1","prompt_id":"turn-1","hook_event_name":"PermissionRequest",\
        "tool_name":"ExitPlanMode","tool_input":{"plan":"\(plan)"}}
        """.utf8)
        let wire: Data
        if let feedback = row.feedback {
            wire = Data("""
            {"kind":"planApproval","responseOptionKey":"\(row.responseOptionKey)","feedback":"\(feedback)"}
            """.utf8)
        } else {
            wire = Data("""
            {"kind":"planApproval","responseOptionKey":"\(row.responseOptionKey)"}
            """.utf8)
        }

        let root = try await runBlockingRelay(product: .claudeCode, stdin: stdin, wire: wire)
        let hookOutput = try #require(root["hookSpecificOutput"] as? [String: Any])
        #expect(hookOutput["hookEventName"] as? String == "PermissionRequest")
        let decision = try #require(hookOutput["decision"] as? [String: Any])

        switch row.expectation {
        case .allow(let mode):
            #expect(decision["behavior"] as? String == "allow")
            // ExitPlanMode is a tool that "needs user interaction": allow must return updatedInput (echoing tool_input).
            let updatedInput = try #require(decision["updatedInput"] as? [String: Any])
            #expect(updatedInput["plan"] as? String == plan)
            let perms = try #require(decision["updatedPermissions"] as? [[String: Any]])
            let setMode = try #require(perms.first)
            #expect(setMode["type"] as? String == "setMode")
            #expect(setMode["mode"] as? String == mode)
            #expect(setMode["destination"] as? String == "session")
        case .denied(let message):
            #expect(decision["behavior"] as? String == "deny")
            #expect(decision["message"] as? String == message)
            #expect(decision["interrupt"] == nil)
        case .rejected:
            #expect(decision["behavior"] as? String == "deny")
            #expect(decision["interrupt"] as? Bool == true)
            let message = try #require(decision["message"] as? String)
            #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

private struct HelperProcessResult {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data

    var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

private func helperURL() -> URL {
    Bundle.main.bundleURL
        .appendingPathComponent("Contents", isDirectory: true)
        .appendingPathComponent("Resources", isDirectory: true)
        .appendingPathComponent("Helpers", isDirectory: true)
        .appendingPathComponent("agent-hook-bridge", isDirectory: false)
}

private func runStatusLine(_ command: String, input: Data) async throws -> HelperProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", command]
    let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    try stdin.fileHandleForWriting.write(contentsOf: input)
    try stdin.fileHandleForWriting.close()
    try await waitForProcessExit(process)
    return HelperProcessResult(
        exitCode: process.terminationStatus,
        stdout: stdout.fileHandleForReading.readDataToEndOfFile(),
        stderr: stderr.fileHandleForReading.readDataToEndOfFile()
    )
}

private func waitForProcessExit(
    _ process: Process,
    timeout: Duration = .seconds(5)
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)

    while process.isRunning && clock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    guard !process.isRunning else {
        process.terminate()
        for _ in 0..<50 where process.isRunning {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
        throw AgentHookBridgeTestError.helperTimedOut
    }
}

private func nextHookFrame(
    from stream: AsyncStream<(HookTransportConnectionID, HookIngestFrame)>,
    timeout: Duration = .seconds(5)
) async throws -> (HookTransportConnectionID, HookIngestFrame)? {
    // The wait for the frame reads the stream inside its group child. A child that awaited an unstructured task would not end
    // with `cancelAll()`, and the group would stay open for as long as no frame came.
    return try await withThrowingTaskGroup(
        of: (HookTransportConnectionID, HookIngestFrame)?.self
    ) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw AgentHookBridgeTestError.helperTimedOut
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else {
            throw AgentHookBridgeTestError.helperTimedOut
        }
        return result
    }
}

private enum AgentHookBridgeTestError: Error {
    case helperTimedOut
}
