import SlashVibeDeviceProtocols
import Foundation

/// Reconstructs only the requests branch of the desktop's Immer state stream.
/// A revision gap invalidates authority; it never produces an empty pending list.
struct CodexIPCRequestState: Sendable {
    enum Update: Equatable {
        case synchronized(conversationID: String, owner: String, requests: [HookJSON])
        case needsSnapshot(conversationID: String)
        case ignored
    }

    private struct State: Sendable {
        let owner: String
        let revision: Int
        let requests: [HookJSON]
    }

    private var states: [String: State] = [:]

    mutating func remove(conversationID: String) {
        states.removeValue(forKey: conversationID)
    }

    mutating func consume(_ payload: Data) -> Update {
        guard let frame = try? JSONDecoder().decode(HookJSON.self, from: payload),
              frame.value(forKey: "type")?.string == "broadcast",
              frame.value(forKey: "method")?.string == "thread-stream-state-changed",
              let params = frame.value(forKey: "params"),
              let id = params.value(forKey: "conversationId")?.string, !id.isEmpty
        else { return .ignored }
        guard let owner = frame.value(forKey: "sourceClientId")?.string, !owner.isEmpty,
              let change = params.value(forKey: "change"),
              let revision = Self.integer(change.value(forKey: "revision"))
        else { return invalidate(id) }

        if change.value(forKey: "type")?.string == "snapshot" {
            if let old = states[id], old.owner == owner, revision < old.revision {
                return .ignored
            }
            guard let state = change.value(forKey: "conversationState"),
                  state.value(forKey: "id")?.string == id,
                  let requests = state.value(forKey: "requests")?.array
            else { return invalidate(id) }
            states[id] = State(owner: owner, revision: revision, requests: requests)
            return .synchronized(conversationID: id, owner: owner, requests: requests)
        }

        guard change.value(forKey: "type")?.string == "patches" else { return invalidate(id) }
        guard let old = states[id] else { return invalidate(id) }
        // An unrelated owner must not overwrite an established stream with a delta.
        guard old.owner == owner else { return .ignored }
        if revision <= old.revision { return .ignored }
        guard Self.integer(change.value(forKey: "baseRevision")) == old.revision,
              let patches = change.value(forKey: "patches")?.array
        else { return invalidate(id) }

        var requests: HookJSON = .array(old.requests)
        for patch in patches {
            guard let path = patch.value(forKey: "path")?.array,
                  let operation = patch.value(forKey: "op")?.string,
                  ["add", "remove", "replace"].contains(operation)
            else { return invalidate(id) }
            if path.isEmpty {
                guard operation == "replace",
                      let root = patch.value(forKey: "value"),
                      root.value(forKey: "id")?.string == id,
                      let replacement = root.value(forKey: "requests")?.array
                else { return invalidate(id) }
                requests = .array(replacement)
            } else if path.first?.string == "requests" {
                guard let changed = Self.applying(
                    operation, path: path.dropFirst(), value: patch.value(forKey: "value"), to: requests
                ) else { return invalidate(id) }
                requests = changed
            }
        }
        guard let complete = requests.array else { return invalidate(id) }
        states[id] = State(owner: owner, revision: revision, requests: complete)
        return .synchronized(conversationID: id, owner: owner, requests: complete)
    }

    private mutating func invalidate(_ id: String) -> Update {
        states.removeValue(forKey: id)
        return .needsSnapshot(conversationID: id)
    }

    static func integer(_ value: HookJSON?) -> Int? {
        guard let number = value?.number, number >= 0, number <= 9_007_199_254_740_991,
              number.rounded() == number else { return nil }
        return Int(number)
    }

    private static func applying(
        _ operation: String, path: ArraySlice<HookJSON>, value: HookJSON?, to node: HookJSON
    ) -> HookJSON? {
        guard let key = path.first else {
            return operation == "remove" ? nil : value
        }
        let tail = path.dropFirst()
        switch node {
        case .array(var values):
            guard let index = integer(key), index <= values.count else { return nil }
            if tail.isEmpty {
                switch operation {
                case "add":
                    guard let value else { return nil }
                    values.insert(value, at: index)
                case "remove":
                    guard index < values.count else { return nil }
                    values.remove(at: index)
                case "replace":
                    guard index < values.count, let value else { return nil }
                    values[index] = value
                default: return nil
                }
            } else {
                guard index < values.count,
                      let changed = applying(operation, path: tail, value: value, to: values[index])
                else { return nil }
                values[index] = changed
            }
            return .array(values)
        case .object(var object):
            guard let key = key.string else { return nil }
            if tail.isEmpty {
                guard operation == "add" || object[key] != nil else { return nil }
                if operation == "remove" {
                    object.removeValue(forKey: key)
                } else {
                    guard let value else { return nil }
                    object[key] = value
                }
            } else {
                guard let child = object[key],
                      let changed = applying(operation, path: tail, value: value, to: child)
                else { return nil }
                object[key] = changed
            }
            return .object(object)
        default: return nil
        }
    }
}
