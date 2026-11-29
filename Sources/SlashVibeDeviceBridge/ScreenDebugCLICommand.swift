import Darwin
import Foundation

private enum DebugCommand: String, Codable { case input, inspect, shipping, version, health }
private enum DebugInput: String, Codable {
    case rotateNext, rotatePrevious, pressPrimary, pressSecondary, dismissSelected
    case switchBoardNext, switchBoardPrevious
}
private struct DebugRequest: Codable {
    let version: Int
    let id: UUID
    let command: DebugCommand
    let input: DebugInput?
    let shipping: String?

    init(version: Int = 1, id: UUID, command: DebugCommand, input: DebugInput?, shipping: String?) {
        self.version = version
        self.id = id
        self.command = command
        self.input = input
        self.shipping = shipping
    }
}
private struct DebugResponse: Codable {
    let version: Int
    let id: UUID?
    let ok: Bool
}

enum ScreenDebugCLICommand {
    static func run(arguments: [String]) -> Int32 {
        do {
            guard arguments.count >= 3, arguments[0] == "debug", arguments[1] == "screen" else {
                throw DebugCLIError.usage
            }
            let command = DebugCommand(rawValue: arguments[2])
            guard let command else { throw DebugCLIError.usage }
            var input: DebugInput?
            var index = 3
            if command == .input {
                guard arguments.indices.contains(index),
                      let parsed = DebugInput(rawValue: arguments[index]) else {
                    throw DebugCLIError.usage
                }
                input = parsed
                index += 1
            }
            var shipping: String?
            if command == .shipping {
                guard arguments.indices.contains(index) else { throw DebugCLIError.usage }
                let value = arguments[index].lowercased()
                guard ["query", "arm", "cancel", "status"].contains(value) else { throw DebugCLIError.usage }
                shipping = value
                index += 1
            }
            var socketPath = defaultSocketPath()
            while index < arguments.count {
                guard arguments[index] == "--socket-path",
                      arguments.indices.contains(index + 1),
                      arguments[index + 1].hasPrefix("/") else {
                    throw DebugCLIError.usage
                }
                socketPath = arguments[index + 1]
                index += 2
            }
            let id = UUID()
            let request = try JSONEncoder().encode(DebugRequest(
                id: id,
                command: command,
                input: input, shipping: shipping
            ))
            let data = try DeviceBridgeSocketClient.exchange(
                request,
                socketPath: socketPath,
                connectTimeout: 5,
                requestWriteTimeout: 5,
                responseTimeout: 60,
                maximumResponseBytes: 64 * 1024
            )
            let response = try JSONDecoder().decode(DebugResponse.self, from: data)
            guard response.version == 1, response.id == id else { throw DebugCLIError.invalidResponse }
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0A]))
            return response.ok ? EXIT_SUCCESS : EXIT_FAILURE
        } catch DebugCLIError.usage {
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            return EX_USAGE
        } catch {
            FileHandle.standardError.write(Data("slashvibe-device-bridge debug: \(error.localizedDescription)\n".utf8))
            return EX_PROTOCOL
        }
    }

    private static func defaultSocketPath() -> String {
        DeviceBridgeAppSupport.runtimeSocketPath("screen-debug.sock")
    }

    private static let usage = "usage: slashvibe-device-bridge debug screen input <kind> [--socket-path <absolute-path>]\n       slashvibe-device-bridge debug screen inspect [--socket-path <absolute-path>]\n       slashvibe-device-bridge debug screen version [--socket-path <absolute-path>]\n       slashvibe-device-bridge debug screen health [--socket-path <absolute-path>]\n       slashvibe-device-bridge debug screen shipping <query|arm|cancel|status> [--socket-path <absolute-path>]"
}

private enum DebugCLIError: Error { case usage, invalidResponse }
