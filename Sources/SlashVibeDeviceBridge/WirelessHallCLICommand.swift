import Darwin
import Foundation

/// Uses only the running App's private socket. The App owns the CDC connection.
enum WirelessHallCLICommand {
    static func run(arguments: [String]) -> Int32 {
        let operations: [String: ScreenFirmwareUpdateControlCommand] = [
            "query": .hallQuery, "start": .hallStart, "cancel": .hallCancel, "status": .hallStatus,
            "range": .hallRange, "stream": .hallStream, "led": .hallLED, "capture": .hallCapture,
            "capture-stop": .hallCaptureStop, "label": .hallLabel
        ]
        var args = arguments
        var socketPath = DeviceBridgeAppSupport.runtimeSocketPath("screen-ota.sock")
        if args.count >= 4, args[args.count - 2] == "--socket-path", args.last!.hasPrefix("/") {
            socketPath = args.removeLast(); args.removeLast()
        }
        func usage() -> Int32 {
            let captureLimit = WirelessHallCapture.Limits.maxDurationSeconds
            FileHandle.standardError.write(Data("usage: slashvibe-device-bridge hall query|start [0...3290]|cancel|status|range <1...3290>|stream <0|1>|led <0|1>|capture [1...\(captureLimit) seconds]|capture-stop|label <transition|docked_closed|docked_open|detached_closed|detached_open> [--socket-path <absolute-path>]\n".utf8))
            return EX_USAGE
        }
        guard (2...3).contains(args.count), args.first == "hall", let command = operations[args[1]] else { return usage() }
        var value: Int?
        var condition: WirelessHallCondition?
        if args.count == 3 {
            if command == .hallLabel { condition = WirelessHallCondition(rawValue: args[2]); guard condition != nil else { return usage() } }
            else {
                guard args[2].utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(args[2]) else { return usage() }
                value = number
            }
        }
        switch command {
        case .hallStart: guard value == nil || (0...3290).contains(value!) else { return usage() }
        case .hallRange: guard let value, (1...3290).contains(value) else { return usage() }
        case .hallStream, .hallLED: guard let value, (0...1).contains(value) else { return usage() }
        case .hallCapture: guard value == nil || (1...WirelessHallCapture.Limits.maxDurationSeconds).contains(value!) else { return usage() }
        case .hallLabel: guard condition != nil else { return usage() }
        default: guard value == nil, condition == nil, args.count == 2 else { return usage() }
        }
        do {
            let request = ScreenFirmwareUpdateControlRequest(id: UUID(), command: command, hallValue: value, hallCondition: condition)
            let data = try DeviceBridgeSocketClient.exchange(try JSONEncoder().encode(request), socketPath: socketPath,
                connectTimeout: 5, requestWriteTimeout: 5, responseTimeout: 45, maximumResponseBytes: 2 * 1024 * 1024)
            let response = try JSONDecoder().decode(ScreenFirmwareUpdateControlResponse.self, from: data)
            guard response.version == 1, response.id == request.id,
                  response.ok ? response.error == nil && response.hallSnapshot != nil : response.error != nil else {
                throw HallCLIError.invalidResponse
            }
            if response.ok, command == .hallStart {
                guard let snapshot = response.hallSnapshot, snapshot.phase == .succeeded,
                      snapshot.observation?.state == .ready, snapshot.observation?.result == .ok,
                      snapshot.observation?.calibrated == true else {
                    throw HallCLIError.invalidResponse
                }
            }
            FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([0x0A]))
            return response.ok ? EXIT_SUCCESS : EXIT_FAILURE
        } catch {
            FileHandle.standardError.write(Data("slashvibe-device-bridge hall: \(error)\n".utf8))
            return EXIT_FAILURE
        }
    }
    private enum HallCLIError: Error { case invalidResponse }
}
