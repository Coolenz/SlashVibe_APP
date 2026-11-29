import Foundation
import Testing
import SlashVibeDomain
import SlashVibeInfrastructure

/// Parsing tests for `CodexRolloutParser` on `update_plan` tool calls.
///
/// Corresponds to source-side parsing of design/claude.md "Task list (TodoList)":
/// - `update_plan` argument `plan[]` → task list snapshot + ordinary tool activity
/// - `explanation` → summary
/// - An empty `plan` array produces an empty-items observation (the reducer clears based on it)
/// - When the `plan` key is missing, only the tool activity is kept
@Suite struct CodexRolloutTodoListParserTests {

    private let session = CodexRolloutSessionMeta(
        threadID: "todo-parser-thread",
        cwd: "/Users/test",
        transcriptPath: "/Users/test/rollout.jsonl",
        startedAt: Date(timeIntervalSince1970: 1_783_000_000)
    )
    private let observedAt = Date(timeIntervalSince1970: 1_783_000_000)
    private let turnKey = "todo-parser-turn"

    private func parseLine(
        _ payload: String,
        currentTurnKey: String? = nil
    ) -> CodexRolloutParser.Output {
        let line = "{\"timestamp\":\"2026-08-03T12:06:39.076Z\",\"type\":\"response_item\",\"payload\":"
            + payload + "}"
        return CodexRolloutParser.parse(
            line: line,
            session: session,
            observedAt: observedAt,
            currentTurnKey: currentTurnKey ?? turnKey
        )
    }

    private func functionCall(name: String, arguments: String, callID: String = "call_00_test123") -> String {
        "{\"type\":\"function_call\",\"id\":\"fc_1\",\"call_id\":\"\(callID)\",\"name\":\"\(name)\",\"arguments\":\(arguments)}"
    }

    // MARK: - update_plan → todo list

    @Test
    func updatePlanCallProducesTodoListObservationAndToolActivity() {
        let output = parseLine(functionCall(
            name: "update_plan",
            arguments: #"{"explanation":"Finish vendor selection research","plan":[{"status":"in_progress","step":"Research vendors"},{"status":"pending","step":"Compare pricing"},{"status":"completed","step":"Write report"}]}"#
        ))

        let todoObservations = output.observations.compactMap { obs -> TodoListObservation? in
            guard case .turn(_, _, .todoList(let todo)) = obs.payload else { return nil }
            return todo
        }
        let todo = try! #require(todoObservations.first)
        #expect(todo.summary == "Finish vendor selection research")
        #expect(todo.items == [
            TodoItemObservation(content: "Research vendors", status: .inProgress),
            TodoItemObservation(content: "Compare pricing", status: .pending),
            TodoItemObservation(content: "Write report", status: .completed),
        ])

        let toolActivities = output.observations.compactMap { obs -> ToolActivityObservation? in
            guard case .activity(_, .tool(let tool)) = obs.payload else { return nil }
            return tool
        }
        let tool = try! #require(toolActivities.first)
        #expect(tool.activityKey == "call_00_test123")
        guard case .started(let operation) = tool.update else {
            Issue.record("expected started tool activity")
            return
        }
        guard case .tool(let name, _) = operation else {
            Issue.record("expected tool operation, got \(operation)")
            return
        }
        #expect(name == "update_plan")
    }

    @Test
    func updatePlanCallCarriesTurnKey() {
        let output = parseLine(functionCall(
            name: "update_plan",
            arguments: #"{"plan":[{"status":"pending","step":"Step one"}]}"#
        ))

        let turnObservation = output.observations.first { obs in
            if case .turn = obs.payload { return true }
            return false
        }
        let obs = try! #require(turnObservation)
        guard case .turn(let turnKey, let parentTurnKey, _) = obs.payload else {
            Issue.record("expected turn payload")
            return
        }
        #expect(turnKey == self.turnKey)
        #expect(parentTurnKey == nil)
    }

    @Test
    func unknownStatusMapsToPending() {
        let output = parseLine(functionCall(
            name: "update_plan",
            arguments: #"{"plan":[{"status":"weird","step":"Unknown status"}]}"#
        ))

        let todo = try! #require(output.observations.compactMap { obs -> TodoListObservation? in
            guard case .turn(_, _, .todoList(let todo)) = obs.payload else { return nil }
            return todo
        }.first)
        #expect(todo.items == [TodoItemObservation(content: "Unknown status", status: .pending)])
    }

    @Test
    func emptyPlanArrayProducesObservationWithEmptyItems() {
        let output = parseLine(functionCall(
            name: "update_plan",
            arguments: #"{"plan":[]}"#
        ))

        let todo = try! #require(output.observations.compactMap { obs -> TodoListObservation? in
            guard case .turn(_, _, .todoList(let todo)) = obs.payload else { return nil }
            return todo
        }.first)
        #expect(todo.items.isEmpty)
        #expect(todo.summary == nil)
    }

    @Test
    func missingPlanKeyOnlyProducesToolActivity() {
        let output = parseLine(functionCall(
            name: "update_plan",
            arguments: #"{"explanation":"no plan"}"#
        ))

        let todoCount = output.observations.filter { obs in
            if case .turn(_, _, .todoList) = obs.payload { return true }
            return false
        }.count
        #expect(todoCount == 0)
        let toolCount = output.observations.filter { obs in
            if case .activity = obs.payload { return true }
            return false
        }.count
        #expect(toolCount == 1)
    }

    @Test
    func stepContentIsTruncatedToSafeLength() {
        let longStep = String(repeating: "x", count: 500)
        let output = parseLine(functionCall(
            name: "update_plan",
            arguments: #"{"plan":[{"status":"pending","step":"\#(longStep)"}]}"#
        ))

        let todo = try! #require(output.observations.compactMap { obs -> TodoListObservation? in
            guard case .turn(_, _, .todoList(let todo)) = obs.payload else { return nil }
            return todo
        }.first)
        #expect(todo.items.first?.content.count == 240)
    }

    // MARK: - Other tools unaffected

    @Test
    func regularToolCallStillProducesOnlyToolActivity() {
        let output = parseLine(functionCall(
            name: "exec_command",
            arguments: #"{"cmd":"ls -la"}"#
        ))

        #expect(output.observations.count == 1)
        guard case .activity(_, .tool(let tool)) = try! #require(output.observations.first).payload else {
            Issue.record("expected tool activity")
            return
        }
        #expect(tool.activityKey == "call_00_test123")
    }
}
