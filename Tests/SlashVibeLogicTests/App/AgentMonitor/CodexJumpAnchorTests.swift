import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Regression: codex jump anchor derivation and session ownership.
///
/// The hook path produces only terminal anchors (`TerminalContextAnchor`) — the GUI bundle environment no longer dispatches deep links
/// (when the codex engine launches a hook it replays a session environment snapshot, so frame-level sniffing is unreliable); GUI deep links and ownership
/// are supplied uniformly by rollout discovery. CLI (terminal) → Apple_Terminal + tty → appleTerminalTab;
/// no terminal info → no anchor produced. rollout directory page (mirror of the GUI session list) → GUI deep link + `.gui`;
/// rescan: window held → terminal anchor + `.cli`; not held and GUI running → GUI deep link + `.gui`.
@Suite struct CodexJumpAnchorTests {

    private let baseDate = Date(timeIntervalSince1970: 1_783_000_000)
    private let sessionID = "019fb7bf-5b5b-7cb0-8169-3d1b6312b850"

    // MARK: - Adapter cases

    @Test
    func cliSessionEmitsTerminalAnchor() {
        let context = HookInvocationContext(
            bundleIdentifier: "com.apple.Terminal",
            capturedAt: baseDate,
            cwd: nil,
            parentPid: nil,
            termProgram: "Apple_Terminal",
            termSessionId: nil,
            tmuxPane: nil,
            tty: "/dev/ttys001"
        )
        let observations = adaptedObservations(context: context)
        let anchors = jumpAnchors(in: observations)

        #expect(anchors.count == 1)
        guard let anchor = anchors.first else { return }
        guard case .terminal = anchor else {
            Issue.record("expected .terminal anchor, got \(anchor)")
            return
        }
    }

    @Test
    func contextsWithoutTerminalAnchorTargetEmitNoAnchor() {
        // A GUI bundle environment dispatches no deep link (env replay is unreliable): the deep-link anchor of GUI sessions and
        // .gui ownership of GUI sessions are supplied at rollout discovery registration (see the discovery cases below).
        let guiBundle = HookInvocationContext(
            bundleIdentifier: "com.openai.codex",
            capturedAt: baseDate,
            cwd: nil,
            parentPid: nil,
            termProgram: nil,
            termSessionId: nil,
            tmuxPane: nil,
            tty: nil
        )
        #expect(jumpAnchors(in: adaptedObservations(context: guiBundle)).isEmpty)

        // No terminal identity at all (bundle / termProgram / tty all missing): likewise produces no anchor.
        let unknown = HookInvocationContext(
            bundleIdentifier: nil,
            capturedAt: baseDate,
            cwd: nil,
            parentPid: nil,
            termProgram: nil,
            termSessionId: nil,
            tmuxPane: nil,
            tty: nil
        )
        #expect(jumpAnchors(in: adaptedObservations(context: unknown)).isEmpty)
    }

    // MARK: - Rollout discovery (manifest-stream driven: C5 rebuild / GUI deep link)

    @Test
    func manifestDiscoveryEmitsReconstructedJumpAnchorForCliHeldSession() async throws {
        let id = "aaaaaaaa-0000-0000-0000-000000000001"
        let held = LockedRolloutBox()
        let world = try await CodexReadLayerWorld.make(
            appRunning: NeverRunningAppStub(),
            cliWindowDetector: CodexCLIWindowDetector(runShell: { [held] executable, args in
                guard let path = held.path else { return nil }
                let lsofOutput = """
                p4242
                f0
                n/dev/ttys000
                f1
                n/dev/ttys000
                f38
                n\(path)
                """
                if executable.lastPathComponent == "lsof" { return lsofOutput }
                if executable.lastPathComponent == "ps" {
                    if args.contains("tty=") { return "ttys000\n" }
                    if args.contains("command=") {
                        switch args[1] {
                        case "4242": return "/usr/local/bin/codex\n"
                        default: return "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal\n"
                        }
                    }
                    if args.contains("ppid=") { return "1\n" }
                }
                return nil
            })
        ) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(dirs: dirs, threadID: id)
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: id, rolloutPath: url.path,
                recencyAt: baseDate.addingTimeInterval(-60))
            held.path = url.standardizedFileURL.path
        }
        defer { Task { await world.teardown() } }

        let collected = await world.flatBatches()
        #expect(!collected.isEmpty)
        #expect(jumpAnchors(in: collected) == [.terminal(.appleTerminalTab(tty: "/dev/ttys000"))])
        // Window held → .cli: terminal-session hook cards stay as before; a failure to resolve the anchor host is likewise .cli.
        #expect(surfaces(in: collected) == [.cli])
    }

    @Test
    func manifestDiscoveryEmitsGuiDeepLinkWhenSessionNotHeldByCliWindow() async throws {
        // lsof has no output → no CLI window holds it → give a deep link when the GUI is reachable (design/agents/codex.md "User actions").
        let id = "aaaaaaaa-0000-0000-0000-000000000002"
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningAppStub(),
            cliWindowDetector: CodexCLIWindowDetector(runShell: { _, _ in nil })
        ) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(dirs: dirs, threadID: id)
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: id, rolloutPath: url.path,
                recencyAt: baseDate.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }

        let collected = await world.flatBatches()
        #expect(!collected.isEmpty)
        #expect(jumpAnchors(in: collected) == [.application(.codexThread(id: id))])
        // Not held ∧ GUI running → .gui: the native approval side channel takes over.
        #expect(surfaces(in: collected) == [.gui])
    }

    private func adaptedObservations(context: HookInvocationContext) -> [AgentObservation] {
        let result = CodexObservationAdapter.observations(
            frameID: "jump-anchor-test",
            payload: sessionStartPayload(),
            context: context,
            deliveryMode: .fireAndForget,
            observedAt: context.capturedAt
        )
        switch result {
        case .success(let observations):
            return observations
        case .failure(let rejection):
            Issue.record("adapter rejected frame: \(rejection)")
            return []
        }
    }

    private func sessionStartPayload() -> Data {
        // Real codex frames always carry transcript_path; a frame without it is treated by the adapter as an
        // ambient suggestion background session and the whole frame is ignored (see CodexAmbientSessionFilterTests).
        Data("""
        {"session_id":"\(sessionID)","hook_event_name":"SessionStart","transcript_path":"/Users/me/.codex/sessions/rollout-\(sessionID).jsonl"}
        """.utf8)
    }

    private func jumpAnchors(in observations: [AgentObservation]) -> [JumpAnchor] {
        observations.compactMap { obs in
            guard case .session(let session) = obs.payload else { return nil }
            guard case .jumpAnchor(let anchor) = session else { return nil }
            return anchor
        }
    }

    private func surfaces(in observations: [AgentObservation]) -> [SessionSurface] {
        observations.compactMap { obs in
            guard case .session(let session) = obs.payload else { return nil }
            guard case .surface(let surface) = session else { return nil }
            return surface
        }
    }
}

/// The GUI is always open (reachable domain non-empty, the manifest discovery and pagination gates let it through).
private struct AlwaysRunningAppStub: AgentAppRunStateSource {
    func isRunning() async -> Bool { true }
    func runningHostProcess() async -> AgentHostProcess? {
        AgentHostProcess(pid: 1000, launchTime: Date(timeIntervalSince1970: 1_783_000_000))
    }
}

/// CLI mode (the GUI is always closed).
private struct NeverRunningAppStub: AgentAppRunStateSource {
    func isRunning() async -> Bool { false }
    func runningHostProcess() async -> AgentHostProcess? { nil }
}

/// A holder-path box written sequentially by the test thread and read asynchronously by the detector closure.
private final class LockedRolloutBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _path: String?
    var path: String? {
        get { lock.lock(); defer { lock.unlock() }; return _path }
        set { lock.lock(); defer { lock.unlock() }; _path = newValue }
    }
}
