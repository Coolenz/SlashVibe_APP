import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// Shared replay harness for contract test scenarios (the shared hook scenarios).
///
/// Scenario assertions are shared across providers: they act on the adapter-normalized `AgentObservation` and do not touch
/// schema differences in the provider's raw JSON; fixtures are encoded per provider, located at
/// `Tests/Fixtures/AgentMonitor/conformance/<provider>/`
/// (synthetic fixtures, separate from the real captures in `replay/`).
/// The replay composition matches production (`AgentMonitorBridgeIngress.adaptAndBind`): each frame is parsed by an independent adapter
/// (stateless), and `HookToolPermissionBinder` is shared across frames.
enum ConformanceHarness {

    struct Frame: Sendable {
        let frameID: String
        let payload: Data
        let context: HookInvocationContext
        let deliveryMode: DeliveryMode
        let observedAt: Date

        /// Whether it is an approval-type frame. Production semantics: approval frames block the relay waiting for write-back (blocking),
        /// other frames are fireAndForget. Decided heuristically by the payload event name.
        var isPermissionRequest: Bool {
            ConformanceHarness.isApprovalPayload(payload)
        }
    }

    struct ReplayResult {
        struct Delivery {
            let frameID: String
            let observations: [AgentObservation]
        }

        /// Per-frame deliveries in replay order; empty observations also take a slot (whole frame ignored ≠ rejected).
        var deliveries: [Delivery] = []
        /// Records of whole-frame rejection by the adapter (by contract should be empty except for invalid frames).
        var rejections: [HookAdapterRejection] = []

        var all: [AgentObservation] { deliveries.flatMap(\.observations) }
    }

    struct DeliveredApproval {
        let requestKey: String
        let capability: UserInputResponseCapability
        let operation: AgentOperation
    }

    struct StartedTool {
        let activityKey: String
        /// Content identity (see `contentIdentity(of:)`), for cross-side matching assertions.
        let identity: String
    }

    enum FixtureError: Error, CustomStringConvertible {
        case missingPayloads(scenario: String)
        case missingContexts(scenario: String)
        case undecodableContext(scenario: String, line: Int)
        case noHookLane(AgentProduct)

        var description: String {
            switch self {
            case .missingPayloads(let scenario):
                return "conformance fixture missing payloads: \(scenario)"
            case .missingContexts(let scenario):
                return "conformance fixture missing contexts: \(scenario)"
            case .undecodableContext(let scenario, let line):
                return "conformance fixture undecodable context: \(scenario) line \(line)"
            case .noHookLane(let product):
                return "\(product) has no hook lane and takes part in no hook scenario"
            }
        }
    }

    /// An agent's place in the shared hook scenarios: its adapter, and where its samples are.
    struct ProviderBinding {
        let product: AgentProduct
        let adapter: any HookObservationAdapter.Type
        /// The folder of the agent's samples under `Tests/Fixtures/AgentMonitor/conformance/`.
        let fixtures: String

        var fixturesDirectory: URL {
            AgentMonitoringFixturePaths.conformanceFixturesDir(provider: fixtures)
        }
    }

    /// An agent's adapter for the hook lane (design/data-plane.md "Hook lane declarations"). The switch is exhaustive: an agent
    /// added to `AgentProduct` says here whether it has hooks. Grok Bot has none and takes part in no hook scenario.
    static func binding(_ product: AgentProduct) -> ProviderBinding? {
        switch product {
        case .claudeCode:
            return ProviderBinding(product: product, adapter: ClaudeObservationAdapter.self, fixtures: "claude")
        case .codex:
            return ProviderBinding(product: product, adapter: CodexObservationAdapter.self, fixtures: "codex")
        case .openCode:
            return ProviderBinding(product: product, adapter: OpenCodeObservationAdapter.self, fixtures: "opencode")
        case .grokBot:
            return nil
        }
    }

    /// Why an agent with a hook lane takes part in no shared scenario.
    enum HookScenarioExemption: Equatable, CustomStringConvertible {
        /// The agent has no samples under `Tests/Fixtures/AgentMonitor/conformance/`.
        case noSamples

        var description: String {
            switch self {
            case .noSamples: "no samples under Tests/Fixtures/AgentMonitor/conformance/"
            }
        }
    }

    /// The agents with a hook lane that no shared scenario runs for, each with its reason. An agent joins the scenarios by itself
    /// when its entry is removed. `ConformanceRegistrationTests` fails when a `.noSamples` entry outlives the samples.
    static let hookScenarioExemptions: [AgentProduct: HookScenarioExemption] = [
        .openCode: .noSamples,
    ]

    /// The agents every shared hook scenario runs for: each agent with a hook lane that has no exemption.
    static let hookScenarioAgents: [AgentProduct] = AgentProduct.allCases.filter { product in
        binding(product) != nil && hookScenarioExemptions[product] == nil
    }

    /// Reads `fixtures/conformance/<agent>/<scenario>.{payloads,contexts}.jsonl` for an agent with a hook lane.
    static func frames(for product: AgentProduct, scenario: String) throws -> [Frame] {
        guard let binding = binding(product) else {
            throw FixtureError.noHookLane(product)
        }
        return try frames(provider: binding.fixtures, scenario: scenario)
    }

    // MARK: - Fixture loading

    /// Reads `fixtures/conformance/<provider>/<scenario>.{payloads,contexts}.jsonl`.
    /// contexts are aligned with payloads by line; a missing line falls back to the first line (same session, same terminal).
    static func frames(provider: String, scenario: String) throws -> [Frame] {
        let dir = AgentMonitoringFixturePaths.conformanceFixturesDir(provider: provider)
        let payloadsURL = dir.appendingPathComponent("\(scenario).payloads.jsonl")
        let contextsURL = dir.appendingPathComponent("\(scenario).contexts.jsonl")
        guard FileManager.default.fileExists(atPath: payloadsURL.path) else {
            throw FixtureError.missingPayloads(scenario: scenario)
        }
        guard FileManager.default.fileExists(atPath: contextsURL.path) else {
            throw FixtureError.missingContexts(scenario: scenario)
        }

        let payloadLines = try readLines(payloadsURL)
        let contextLines = try readLines(contextsURL)
        let contexts = try contextLines.enumerated().map { index, line -> HookInvocationContext in
            guard let context = try? JSONDecoder().decode(HookInvocationContext.self, from: Data(line.utf8)) else {
                throw FixtureError.undecodableContext(scenario: scenario, line: index)
            }
            return context
        }
        guard let fallbackContext = contexts.first else {
            throw FixtureError.missingContexts(scenario: scenario)
        }

        return payloadLines.enumerated().map { index, line in
            let context = index < contexts.count ? contexts[index] : fallbackContext
            let payload = Data(line.utf8)
            return Frame(
                frameID: "\(scenario)#\(index)",
                payload: payload,
                context: context,
                deliveryMode: isApprovalPayload(payload) ? .blocking : .fireAndForget,
                observedAt: context.capturedAt
            )
        }
    }

    /// Approval-frame decision: Claude / Codex hooks carry the PermissionRequest event name,
    /// OpenCode carries permission.asked.
    static func isApprovalPayload(_ payload: Data) -> Bool {
        payload.range(of: Data("PermissionRequest".utf8)) != nil
            || payload.range(of: Data("\"permission.asked\"".utf8)) != nil
    }

    // MARK: - Replay

    /// Replays a round in `order` (frames index order), simulating the frame arrival order across relay connections.
    /// Each call uses a fresh binder — different orders do not contaminate each other.
    static func replay(
        frames: [Frame],
        order: [Int],
        adapter: any HookObservationAdapter.Type
    ) -> ReplayResult {
        var binder = HookToolPermissionBinder()
        var result = ReplayResult()
        for index in order {
            let frame = frames[index]
            switch adapter.observations(
                frameID: frame.frameID,
                payload: frame.payload,
                context: frame.context,
                deliveryMode: frame.deliveryMode,
                observedAt: frame.observedAt
            ) {
            case .success(let observations):
                let bound = binder.apply(observations)
                result.deliveries.append(ReplayResult.Delivery(frameID: frame.frameID, observations: bound))
            case .failure(let rejection):
                result.rejections.append(rejection)
            }
        }
        return result
    }

    // MARK: - Replay through reducer

    struct ReducerStep {
        let frameID: String
        /// The registry after reducing all observations of this frame.
        let registry: AgentPresenceIndex
        /// The cumulative effects produced by this frame.
        let effects: [AgentMonitorEffect]
    }

    /// Replays in frame order and reduces frame by frame (adapter → binder → reducer), recording the registry and
    /// effects after each frame. Used by approval / lifecycle scenarios; the binder semantics match the production ingress,
    /// and the reducer folds the way the coordinator's serial ingest does.
    static func replayThroughReducer(
        frames: [Frame],
        adapter: any HookObservationAdapter.Type
    ) -> (steps: [ReducerStep], rejections: [HookAdapterRejection]) {
        var binder = HookToolPermissionBinder()
        var registry = AgentPresenceIndex()
        var steps: [ReducerStep] = []
        var rejections: [HookAdapterRejection] = []
        for frame in frames {
            switch adapter.observations(
                frameID: frame.frameID,
                payload: frame.payload,
                context: frame.context,
                deliveryMode: frame.deliveryMode,
                observedAt: frame.observedAt
            ) {
            case .success(let observations):
                let bound = binder.apply(observations)
                var effects: [AgentMonitorEffect] = []
                for observation in bound {
                    let reduction = AgentObservationReducer.reduce(observation, in: registry)
                    registry = reduction.registry
                    effects.append(contentsOf: reduction.effects)
                }
                // Simulate the liveness scanner — after each frame send candidates
                // .alive to mark them present (same order as production: observation → liveness). Present /
                // ended sessions are unaffected.
                for sessionID in registry.sessions.keys {
                    guard case .candidate = registry.sessions[sessionID] else { continue }
                    let livenessReduction = LivenessReducer.reduce(
                        SessionLivenessEvent(
                            sessionID: sessionID,
                            liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                            checkedAt: frame.observedAt
                        ),
                        in: registry
                    )
                    registry = livenessReduction.registry
                    effects.append(contentsOf: livenessReduction.effects)
                }
                steps.append(ReducerStep(frameID: frame.frameID, registry: registry, effects: effects))
            case .failure(let rejection):
                rejections.append(rejection)
            }
        }
        return (steps, rejections)
    }

    // MARK: - Shared accessors

    /// All delivered approval requests, for binding assertions.
    static func approvalRequests(in result: ReplayResult) -> [DeliveredApproval] {
        result.deliveries.flatMap { delivery in
            delivery.observations.compactMap { observation -> DeliveredApproval? in
                guard case .activity(_, .userInput(let ui)) = observation.payload,
                      case .requested(.approval(let approval)) = ui.update
                else { return nil }
                return DeliveredApproval(
                    requestKey: ui.requestKey,
                    capability: approval.responseCapability,
                    operation: approval.prompt.operation
                )
            }
        }
    }

    /// All delivered tool started events, for asserting the expected binding targets (activityKey = tool_use_id / call_id).
    static func startedTools(in result: ReplayResult) -> [StartedTool] {
        result.deliveries.flatMap { delivery in
            delivery.observations.compactMap { observation -> StartedTool? in
                guard case .activity(_, .tool(let tool)) = observation.payload,
                      case .started(let operation) = tool.update,
                      let identity = contentIdentity(of: operation)
                else { return nil }
                return StartedTool(
                    activityKey: tool.activityKey,
                    identity: identity
                )
            }
        }
    }

    /// Content identity of the operation: full shell command / tool name + input summary / description text. tool started and
    /// approval share the same function, ensuring binding assertions compare in the same space (isomorphic to the binder's
    /// contentKey matching semantics).
    static func contentIdentity(of operation: AgentOperation) -> String? {
        switch operation {
        case .shell(let command):
            return command
        case .tool(let name, let inputSummary):
            return name + "|" + (inputSummary ?? "")
        case .mcpTool(let server, let tool, let inputSummary):
            // Isomorphic to the mcpTool branch of HookToolPermissionBinder.contentKey
            // (server ownership participates in the content identity).
            return "mcpTool|" + server + "|" + tool + "|" + (inputSummary ?? "")
        case .described(let text):
            return text
        }
    }

    /// All subagent turns (parentTurnID non-empty), for cross-provider assertions.
    static func subagentTurns(in registry: AgentPresenceIndex) -> [Turn] {
        registry.presentPresences.values.flatMap { presence in
            presence.turns.values.filter { $0.parentTurnID != nil }
        }
    }

    // MARK: - Helpers

    private static func readLines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
    }
}
