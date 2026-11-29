//
//  Conformance driver for the Swift PluginLink client.
//
//  Compiled together with PluginLinkClient.swift and run as a plugin process by
//  Tests/.../PluginSDKConformanceTests. It speaks the same line protocol as
//  sdk/node/test/helpers/driver.js, so one harness drives both libraries:
//
//    stdin, one JSON object per line, each answered by an "ack" carrying its id:
//      { "id": 1, "cmd": "on",   "name": "<source>" }            forward an event each time it fires
//      { "id": 2, "cmd": "call", "path": "device.render", "args": [...] }
//      { "id": 3, "cmd": "get",  "path": "mic.format", "args": ["key"] }
//                                                                 read a property (or call it); answers "value"
//      { "id": 4, "cmd": "run", "activateDelayMs": 0, "deactivateDelayMs": 0 }
//    stdout, lines prefixed with "@@sv ": { "event": "<name>", "value": ... }
//      "ack"      the command with this id was processed; its value is the id
//      "value"    answer to "get": { path, value }
//      "activated" / "deactivated"   the extension's activate() / deactivate() ran
//      "<source>" an event the test asked for with "on"
//

import Darwin
import Foundation

private let prefix = "@@sv "

private func report(_ event: String, _ value: Any) {
    let data = try? JSONSerialization.data(withJSONObject: ["event": event, "value": value], options: [.sortedKeys])
    let line = data.flatMap { String(data: $0, encoding: .utf8) }
        ?? "{\"event\":\"driverError\",\"value\":\"could not encode a report\"}"
    // Synchronous, so that reports keep their order with the ack that follows them.
    fputs(prefix + line + "\n", stdout)
    fflush(stdout)
}

private func report(_ event: String, _ value: SlashVibeJSON?) {
    report(event, value.map(anyValue) ?? NSNull())
}

/// A dictionary without the entries whose value is nil.
private func fields(_ entries: [(String, Any?)]) -> [String: Any] {
    var result: [String: Any] = [:]
    for (key, value) in entries where value != nil {
        result[key] = value!
    }
    return result
}

private func anyValue(_ json: SlashVibeJSON) -> Any {
    switch json {
    case .null: return NSNull()
    case .bool(let value): return value
    case .number(let value): return value
    case .string(let value): return value
    case .array(let value): return value.map(anyValue)
    case .object(let value): return value.mapValues(anyValue)
    }
}

private func jsonValue(_ any: Any) -> SlashVibeJSON? {
    guard let data = try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed]) else { return nil }
    return try? JSONDecoder().decode(SlashVibeJSON.self, from: data)
}

private func bytes(_ any: Any) -> Data? {
    (any as? [Int]).map { Data($0.map { UInt8(truncatingIfNeeded: $0) }) }
}

private func micFields(_ format: SlashVibeMicFormat) -> [String: Any] {
    ["sampleRate": format.sampleRate, "channels": format.channels, "encoding": format.encoding]
}

private final class DriverExtension: SlashVibeExtension {
    static let shared = DriverExtension()

    var activateDelayMs = 0
    var deactivateDelayMs = 0
    private(set) var context: SlashVibeContext?

    func activate(_ context: SlashVibeContext) {
        self.context = context
        if activateDelayMs > 0 { Thread.sleep(forTimeInterval: Double(activateDelayMs) / 1000) }
        report("activated", NSNull())
    }

    func deactivate() {
        if deactivateDelayMs > 0 { Thread.sleep(forTimeInterval: Double(deactivateDelayMs) / 1000) }
        report("deactivated", NSNull())
    }
}

private func reportValue(_ event: String, _ value: SlashVibeJSON?) {
    report(event, value.map(anyValue) ?? NSNull())
}

private func subscribe(to source: String) {
    switch source {
    case "device.visible":
        SlashVibe.Device.onVisible { report("device.visible", true) }
        SlashVibe.Device.onHidden { report("device.visible", false) }
    case "device.key":
        SlashVibe.Device.onKey { report("device.key", ["key": $0.rawValue, "action": "click"]) }
    case "device.keyEvent":
        SlashVibe.Device.onKeyEvent { event in
            report("device.keyEvent", ["key": event.key, "pressed": event.pressed, "sequence": event.sequence,
                                       "eventTimeMs": event.eventTimeMs, "generation": event.generation])
        }
    case "device.joystick":
        SlashVibe.Device.onJoystick { event in
            report("device.joystick", fields([
                ("direction", event.direction?.rawValue),
                ("reset", event.reset ? true : nil),
                ("sequence", event.sequence),
                ("eventTimeMs", event.eventTimeMs),
                ("generation", event.generation),
            ]))
        }
    case "device.select": SlashVibe.Device.onSelect { report("device.select", $0) }
    case "device.denied": SlashVibe.Device.onDenied { report("device.denied", $0) }
    case "device.stopped": SlashVibe.Device.onStopped { report("device.stopped", $0) }
    case "device.frameRejected": SlashVibe.Device.onFrameRejected { report("device.frameRejected", $0) }
    case "mic.subscribed": SlashVibe.Mic.onSubscribed { report("mic.subscribed", micFields($0)) }
    case "mic.frame":
        SlashVibe.Mic.onFrame { pcm, format in
            report("mic.frame", ["bytes": pcm.count, "format": micFields(format)])
        }
    case "mic.denied": SlashVibe.Mic.onDenied { report("mic.denied", $0) }
    case "mic.stopped": SlashVibe.Mic.onStopped { report("mic.stopped", $0) }
    case "page.message": SlashVibe.Page.onMessage { reportValue("page.message", $0) }
    case "config.changed":
        SlashVibe.Config.onChange { change in
            report("config.changed", fields([
                ("change", fields([("key", change.key), ("value", change.value.map(anyValue))])),
                ("valueNow", SlashVibe.Config.get(change.key).map(anyValue)),
            ]))
        }
    case "language.changed": SlashVibe.Env.onLanguageChange { report("language.changed", $0.rawValue) }
    case "host.error": SlashVibe.onHostError { report("host.error", ["code": $0.code, "message": $0.message]) }
    case "link.message":
        SlashVibe.Link.onMessage { message in
            var value = message.fields.mapValues(anyValue)
            value["op"] = message.op
            report("link.message", value)
        }
    default:
        report("driverError", "unknown source \"\(source)\"")
    }
}

private func call(_ path: String, _ args: [Any]) {
    let first = args.first
    switch path {
    case "device.render":
        do {
            let data = try JSONEncoder().encode(first.flatMap(jsonValue))
            SlashVibe.Device.render(try JSONDecoder().decode(SlashVibeViewNode.self, from: data))
        } catch {
            report("driverError", String(describing: error))
        }
    case "device.sendFrame":
        if let data = first.flatMap(bytes) { SlashVibe.Device.sendFrame(jpeg: data) }
    case "device.sendSpeaker":
        if let data = first.flatMap(bytes) { SlashVibe.Device.sendSpeaker(pcm: data) }
    case "device.stop": SlashVibe.Device.stop()
    case "device.start": SlashVibe.Device.start(fps: first as? Int)
    case "mic.subscribe":
        if let origin = (first as? String).flatMap({ SlashVibeMicOrigin(rawValue: $0) }) {
            SlashVibe.Mic.subscribe(origin)
        }
    case "mic.unsubscribe": SlashVibe.Mic.unsubscribe()
    case "page.post":
        if let value = first.flatMap(jsonValue) { SlashVibe.Page.post(value) }
    case "sidebar.setBadge": SlashVibe.Sidebar.setBadge(first as? String)
    case "state.set":
        if let key = first as? String, args.count > 1, let value = jsonValue(args[1]) {
            DriverExtension.shared.context?.state.set(key, value)
        }
    case "log":
        let text = (first as? String)
            ?? first.flatMap(jsonValue).flatMap { try? JSONEncoder().encode($0) }
            .flatMap { String(data: $0, encoding: .utf8) }
            ?? ""
        // The line protocol uses the JavaScript level names.
        let name = args.count > 1 ? args[1] as? String ?? "" : ""
        let level = SlashVibeLogLevel(rawValue: name == "warn" ? "warning" : name) ?? .info
        SlashVibe.log(text, level: level)
    default:
        report("driverError", "unknown call \"\(path)\"")
    }
}

private func get(_ path: String, _ args: [Any]) {
    let key = args.first as? String
    let value: Any?
    switch path {
    case "device.parameters":
        if let parameters = SlashVibe.Device.parameters {
            value = ["width": parameters.width, "height": parameters.height,
                     "logicalWidth": parameters.logicalWidth, "logicalHeight": parameters.logicalHeight,
                     "format": parameters.format, "maxFrameBytes": parameters.maxFrameBytes, "fps": parameters.fps]
        } else {
            value = NSNull()
        }
    case "mic.format":
        if let format = SlashVibe.Mic.format {
            value = micFields(format)
        } else {
            value = NSNull()
        }
    case "mic.subscribed": value = SlashVibe.Mic.subscribed
    case "mic.origin": value = SlashVibe.Mic.origin?.rawValue ?? NSNull()
    case "env.language": value = SlashVibe.Env.language.rawValue
    case "env.configPath": value = SlashVibe.Env.configPath ?? NSNull()
    case "env.dataPath": value = SlashVibe.Env.dataPath ?? NSNull()
    case "ready": value = SlashVibe.ready
    case "capabilities": value = SlashVibe.capabilities.sorted()
    case "config.get": value = key.flatMap(SlashVibe.Config.get).map(anyValue)
    case "state.get": value = key.flatMap { DriverExtension.shared.context?.state.get($0) }.map(anyValue)
    default:
        report("driverError", "unknown get \"\(path)\"")
        return
    }
    report("value", fields([("path", path), ("value", value)]))
}

private func handle(_ command: [String: Any]) {
    switch command["cmd"] as? String {
    case "on": subscribe(to: command["name"] as? String ?? "")
    case "call": call(command["path"] as? String ?? "", command["args"] as? [Any] ?? [])
    case "get": get(command["path"] as? String ?? "", command["args"] as? [Any] ?? [])
    default: break
    }
    if let id = command["id"] { report("ack", id) }
}

@main
struct ConformanceDriver {
    static func main() {
        // Reaches the library before any command: without the app's environment it exits here.
        _ = PluginLinkClient.shared
        // SlashVibe.run(_:) never returns, so "run" is read here on the main thread, before there
        // is a run loop: its ack has to go out before the library takes the thread.
        var started = false
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let command = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if command["cmd"] as? String == "run" {
                let plugin = DriverExtension.shared
                plugin.activateDelayMs = command["activateDelayMs"] as? Int ?? 0
                plugin.deactivateDelayMs = command["deactivateDelayMs"] as? Int ?? 0
                if let id = command["id"] { report("ack", id) }
                started = true
                break
            }
            handle(command)
        }
        guard started else {
            report("driverError", "stdin ended before a run command")
            return
        }
        // The library holds the main thread from here on: the remaining commands are read elsewhere.
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine() {
                DispatchQueue.main.async {
                    guard let data = line.data(using: .utf8),
                          let command = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                    handle(command)
                }
            }
        }
        SlashVibe.run(DriverExtension.shared)
    }
}
