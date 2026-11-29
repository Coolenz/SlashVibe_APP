import Darwin
import Foundation

// SlashVibe Device Bridge
//
// This tool is the private control plane between the Mac host app and the device (ESP32-P4 Screen, etc.),
// and is unrelated to the Agent hook relay. It currently provides the Screen OTA control subcommands:
//
//   slashvibe-device-bridge ota status [--socket-path <path>]
//   slashvibe-device-bridge ota restart [--socket-path <path>]
//   slashvibe-device-bridge ota preflight --image <bin> [--socket-path <path>]
//   slashvibe-device-bridge ota install --image <bin> [--socket-path <path>]
//   slashvibe-device-bridge ota reconcile [--socket-path <path>]

@main
struct SlashVibeDeviceBridge {
    static func main() {
        signal(SIGPIPE, SIG_IGN)

        let arguments = CommandLine.arguments
        guard let command = arguments.dropFirst().first,
              command == "ota" || command == "debug" || command == "hall" else {
            FileHandle.standardError.write(Data(usage.utf8))
            exit(EX_USAGE)
        }

        if command == "hall" {
            exit(WirelessHallCLICommand.run(arguments: Array(arguments.dropFirst())))
        }
        if command == "debug" {
            exit(ScreenDebugCLICommand.run(arguments: Array(arguments.dropFirst())))
        }
        exit(ScreenFirmwareUpdateOTACommand.run(arguments: Array(arguments.dropFirst())))
    }

    private static let usage = """
    usage: slashvibe-device-bridge hall query|start [mV]|cancel|status|range <mV>|stream <0|1>|led <0|1>|capture [seconds]|capture-stop|label <condition> [--socket-path <absolute-path>]
           slashvibe-device-bridge ota status [--socket-path <absolute-path>]
           slashvibe-device-bridge ota restart [--socket-path <absolute-path>]
           slashvibe-device-bridge ota preflight --image <absolute-bin> [--socket-path <absolute-path>]
           slashvibe-device-bridge ota install --image <absolute-bin> [--socket-path <absolute-path>]
           slashvibe-device-bridge ota reconcile [--socket-path <absolute-path>]
           slashvibe-device-bridge debug screen input <kind> [--socket-path <absolute-path>]
           slashvibe-device-bridge debug screen inspect [--socket-path <absolute-path>]
    """
}
