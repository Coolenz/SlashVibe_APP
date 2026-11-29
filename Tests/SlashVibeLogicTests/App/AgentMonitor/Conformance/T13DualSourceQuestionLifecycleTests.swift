import Foundation
import SlashVibeApplication
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// A provider that declares both a hook and a persisted source must have either source close the
/// AskUserQuestion lifecycle independently; duplicates or either arrival order across the two sources must not leave a duplicate or running activity.
@Suite struct T13DualSourceQuestionLifecycleTests {

    private let scenario = "t13-dual-source-question"
    private let sessionKey = "6e3c1524-781f-48f1-8196-7b40b6e4c289"
    private let toolKey = "call_00_NHzNElQ1xxu2pBCuky815747"
    private let turnKey = "ec39b3cd-af40-4f35-9d0f-c34a5b6959d7"

    @Test
    func hookAloneClosesQuestionAndTool() throws {
        let observations = try hookObservations()

        assertCompleteLifecycle(in: observations)
        assertFinalState(reducing: observations)
    }

    @Test
    func transcriptAloneClosesQuestionAndTool() async throws {
        let observations = try await transcriptObservations()

        assertCompleteLifecycle(in: observations)
    }

    @Test(arguments: [true, false])
    func mixedSourcesRemainIdempotent(transcriptFirst: Bool) async throws {
        let hook = try hookObservations()
        let transcript = try await transcriptObservations()
        let observations = transcriptFirst ? transcript + hook : hook + transcript

        assertFinalState(reducing: observations)
    }

    private func assertCompleteLifecycle(
        in observations: [AgentObservation],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let facts = LifecycleFacts(observations: observations, toolKey: toolKey)
        #expect(facts.toolStarted, sourceLocation: sourceLocation)
        #expect(facts.questionRequested, sourceLocation: sourceLocation)
        #expect(facts.questionAnswered, sourceLocation: sourceLocation)
        #expect(facts.toolEnded, sourceLocation: sourceLocation)
    }

    private func assertFinalState(
        reducing observations: [AgentObservation],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var registry = AgentPresenceIndex()
        for observation in observations {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }

        // direct/persisted events create candidates; probing .alive turns them present,
        // then the final state is verified (content reduction is independent of presence).
        let sessionID = SessionID(product: .claudeCode, productSessionID: sessionKey)
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: Date(timeIntervalSince1970: 1_785_486_720).addingTimeInterval(60)),
            in: registry).registry

        let presence = registry.presentPresences[sessionID]
        let turn = presence?.turns[TurnID(sessionID: sessionID, turnKey: turnKey)]
        let tools = turn?.activityLog.activities.compactMap { activity -> ToolActivity? in
            guard case .tool(let tool) = activity else { return nil }
            return tool
        } ?? []

        #expect(tools.count == 1, sourceLocation: sourceLocation)
        let toolIsTerminal: Bool = {
            guard let state = tools.first?.state else { return false }
            if case .running = state { return false }
            return true
        }()
        #expect(toolIsTerminal, sourceLocation: sourceLocation)
        #expect(turn?.inputInbox.nextQuestion == nil, sourceLocation: sourceLocation)
    }

    private func hookObservations() throws -> [AgentObservation] {
        let frames = try ConformanceHarness.frames(provider: "claude", scenario: "\(scenario).hook")
        let result = ConformanceHarness.replay(
            frames: frames,
            order: Array(frames.indices),
            adapter: ClaudeObservationAdapter.self
        )
        #expect(result.rejections.isEmpty)
        return result.all
    }

    private func transcriptObservations() async throws -> [AgentObservation] {
        let fixtureURL = AgentMonitoringFixturePaths
            .conformanceFixturesDir(provider: "claude")
            .appendingPathComponent("\(scenario).transcript.jsonl")
        let now = Date(timeIntervalSince1970: 1_785_486_720)
        // Path: registry entry discovery -> tail pool replay. The fixture is copied into
        // `<projectsRoot>/-fixture/`, and the registry entry cwd is "/fixture" (matches after munging).
        let world = try await ClaudeReadLayerWorld.make(
            isToolReachable: { true },
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { now }
        ) { dirs in
            let project = dirs.projectsRoot.appendingPathComponent("-fixture", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: fixtureURL,
                to: project.appendingPathComponent("\(sessionKey).jsonl"))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs, pid: 6001, sessionID: sessionKey,
                startedAt: now, cwd: "/fixture")
        }
        defer { Task { await world.teardown() } }

        let discovered = await world.flatBatches()   // discovery creates cards
        world.tickTails()                            // replay
        let replayed = await world.flatBatches()
        return discovered + replayed
    }
}

struct LifecycleFacts {
    var toolStarted = false
    var questionRequested = false
    var questionAnswered = false
    var toolEnded = false

    init(observations: [AgentObservation], toolKey: String) {
        for observation in observations {
            guard case .activity(_, let activity) = observation.payload else { continue }
            switch activity {
            case .tool(let tool) where tool.activityKey == toolKey:
                switch tool.update {
                case .started:
                    toolStarted = true
                case .ended, .failed:
                    toolEnded = true
                }
            case .userInput(let input) where input.requestKey == toolKey:
                switch input.update {
                case .requested(.question):
                    questionRequested = true
                case .resolved(.questionAnswered):
                    questionAnswered = true
                default:
                    break
                }
            default:
                break
            }
        }
    }
}
