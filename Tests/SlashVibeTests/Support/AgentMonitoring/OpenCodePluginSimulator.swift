import Foundation
import SlashVibeDeviceProtocols

/// A Swift reimplementation of the field-completion rules of the OpenCode server plugin: turns raw events in replay samples into the frames the plugin actually
/// delivers to the relay. The rules correspond one by one to `OpenCodePluginTemplates.server` (allowlist, turn key,
/// prompt FIFO, latest text, tool name, parent session attribution, tool result trimming), serving as an executable description of the plugin contract.
/// Samples are freshly captured and do not simulate service-restart replay filtering.
struct OpenCodePluginSimulator {
    struct Frame {
        let type: String
        let payload: Data
        let blocking: Bool
    }

    static let forwarded: Set<String> = [
        "session.created", "session.renamed", "session.moved", "session.archived",
        "session.unarchived", "session.deleted",
        "session.execution.started", "session.execution.succeeded",
        "session.execution.failed", "session.execution.interrupted",
        "session.tool.called", "session.tool.success", "session.tool.failed",
        "permission.asked", "permission.replied",
        "form.created", "form.replied", "form.cancelled",
    ]
    private static let turnEnd: Set<String> = [
        "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted",
    ]
    private static let toolEvents: Set<String> = [
        "session.tool.called", "session.tool.success", "session.tool.failed",
    ]

    private struct SessionState {
        var directory: String?
        var parentID: String?
        var turnKey: String?
        var turnActive = false
        var prompts: [String?] = []
        var promptText: String?
        var lastText: String?
    }

    private var sessions: [String: SessionState] = [:]
    private var tools: [String: String] = [:]

    static func frames(scenario: String) throws -> [Frame] {
        let url = AgentMonitoringFixturePaths.openCodeEventsDir()
            .appendingPathComponent("\(scenario).events.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        var simulator = OpenCodePluginSimulator()
        return try lines.compactMap { line in
            let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            return simulator.handle(event)
        }
    }

    static func scenarioNames() throws -> [String] {
        let dir = AgentMonitoringFixturePaths.openCodeEventsDir()
        return try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".events.jsonl") }
            .map { String($0.dropLast(".events.jsonl".count)) }
            .sorted()
    }

    mutating func handle(_ event: [String: Any]) -> Frame? {
        let type = event["type"] as! String
        let data = event["data"] as? [String: Any] ?? [:]
        let created = (event["created"] as! NSNumber).doubleValue
        let sessionID = type == "form.created"
            ? (data["form"] as? [String: Any])?["sessionID"] as? String
            : data["sessionID"] as? String

        switch type {
        case "session.created":
            sessions[sessionID!, default: .init()].directory = (data["location"] as? [String: Any])?["directory"] as? String
            sessions[sessionID!, default: .init()].parentID = data["parentID"] as? String
        case "session.moved":
            if let directory = (data["location"] as? [String: Any])?["directory"] as? String {
                sessions[sessionID!, default: .init()].directory = directory
            }
        case "session.inbox.enqueued":
            let item = data["item"] as? [String: Any]
            let state = sessions[sessionID!, default: .init()]
            if item?["type"] as? String == "user", !state.turnActive || item?["delivery"] as? String == "queue" {
                sessions[sessionID!, default: .init()].prompts.append((item?["payload"] as? [String: Any])?["text"] as? String)
            }
            return nil
        case "session.execution.started":
            var state = sessions[sessionID!, default: .init()]
            state.turnKey = String(Int64(created))
            state.turnActive = true
            state.promptText = state.prompts.isEmpty ? nil : state.prompts.removeFirst()
            state.lastText = nil
            sessions[sessionID!] = state
        case "session.text.ended":
            sessions[sessionID!, default: .init()].lastText = data["text"] as? String
            return nil
        case "session.tool.input.started":
            tools[data["id"] as! String] = data["name"] as? String
            return nil
        default:
            break
        }
        if Self.turnEnd.contains(type), let sessionID { sessions[sessionID]?.turnActive = false }
        guard Self.forwarded.contains(type) else { return nil }

        let state = sessionID.flatMap { sessions[$0] }
        var supplement: [String: Any] = [:]
        if let turnKey = state?.turnKey { supplement["turnKey"] = turnKey }
        if Self.toolEvents.contains(type), let id = data["id"] as? String, let name = tools[id] {
            supplement["toolName"] = name
        }
        if let parentID = state?.parentID {
            supplement["parentSessionID"] = parentID
            if let parentTurn = sessions[parentID]?.turnKey { supplement["parentTurnKey"] = parentTurn }
        }
        if type == "session.execution.started", let prompt = state?.promptText { supplement["promptText"] = prompt }
        if Self.turnEnd.contains(type), let text = state?.lastText { supplement["lastText"] = text }

        var forwardedData = data
        if type == "session.tool.success" {
            forwardedData = ["sessionID": data["sessionID"] ?? NSNull(), "id": data["id"] ?? NSNull()]
            if let todos = (data["metadata"] as? [String: Any])?["todos"] { forwardedData["metadata"] = ["todos": todos] }
        } else if type == "session.tool.failed" {
            forwardedData = ["sessionID": data["sessionID"] ?? NSNull(), "id": data["id"] ?? NSNull(), "error": data["error"] ?? NSNull()]
        }
        var payload: [String: Any] = [
            "id": event["id"]!, "type": type, "created": event["created"]!,
            "data": forwardedData, "slashvibe": supplement,
        ]
        if let directory = state?.directory { payload["cwd"] = directory }
        return Frame(
            type: type,
            payload: try! JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
            blocking: type == "permission.asked"
        )
    }
}
