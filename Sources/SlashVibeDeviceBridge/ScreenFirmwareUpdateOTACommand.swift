import Darwin
import Foundation

enum ScreenFirmwareUpdateOTACommand {
    private enum Operation: String {
        case workflowStatus = "workflow-status"
        case cancelWaiting = "cancel-waiting"
        case workflowReconcile = "workflow-reconcile"
        case resetFailed = "reset-failed"
        case status
        case inspect
        case txusb
        case restart
        case preflight
        case install
        case reconcile

        var responseTimeout: TimeInterval {
            switch self {
            case .status, .inspect, .txusb, .restart, .preflight, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
                30
            case .reconcile:
                120
            case .install:
                30 * 60
            }
        }

        var isWorkflow: Bool { [.workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed].contains(self) }

        var requiresImage: Bool {
            self == .preflight || self == .install
        }
    }

    private struct Invocation {
        let operation: Operation
        let imagePath: String?
        let target: DeviceFirmwareTarget?
        let manifestPath: String?
        let socketPath: String
    }

    enum CommandError: Error, LocalizedError {
        case usage(String)
        case unsafeSocketPath
        case socketPathTooLong
        case connectionFailed(Int32)
        case peerValidationFailed
        case requestEncodingFailed
        case requestWriteFailed(Int32)
        case responseTimedOut
        case responseTooLarge
        case malformedResponse
        case responseVersionMismatch(Int)
        case responseIDMismatch

        var errorDescription: String? {
            switch self {
            case .usage(let detail):
                detail
            case .unsafeSocketPath:
                "The Screen OTA control path is not a private owner-owned Unix socket."
            case .socketPathTooLong:
                "The Screen OTA control socket path is too long."
            case .connectionFailed(let code):
                "Cannot connect to the SlashVibe Screen OTA service (errno \(code))."
            case .peerValidationFailed:
                "The Screen OTA service is not owned by the current user."
            case .requestEncodingFailed:
                "Cannot encode the Screen OTA request."
            case .requestWriteFailed(let code):
                "Cannot send the Screen OTA request (errno \(code))."
            case .responseTimedOut:
                "The Screen OTA service did not reach a terminal response before the deadline."
            case .responseTooLarge:
                "The Screen OTA response exceeded the local safety limit."
            case .malformedResponse:
                "The Screen OTA service returned a malformed response."
            case .responseVersionMismatch(let version):
                "Unsupported Screen OTA response version \(version)."
            case .responseIDMismatch:
                "The Screen OTA response does not match the current request."
            }
        }
    }

    private static let maximumResponseBytes = 256 * 1024
    private static let maximumImagePathBytes = 32 * 1024
    private static let connectTimeout: TimeInterval = 5
    private static let requestWriteTimeout: TimeInterval = 5

    static func run(arguments: [String]) -> Int32 {
        do {
            let invocation = try parse(arguments: arguments)
            let requestID = UUID()
            let request: Data
            do {
                request = try JSONEncoder().encode(
                    ScreenFirmwareUpdateControlRequest(
                        id: requestID,
                        command: controlCommand(for: invocation.operation),
                        path: invocation.imagePath,
                        target: invocation.target,
                        manifestPath: invocation.manifestPath
                    )
                )
            } catch {
                throw CommandError.requestEncodingFailed
            }
            let response = try DeviceBridgeSocketClient.exchange(
                request,
                socketPath: invocation.socketPath,
                connectTimeout: connectTimeout,
                requestWriteTimeout: requestWriteTimeout,
                responseTimeout: invocation.operation.responseTimeout,
                maximumResponseBytes: maximumResponseBytes
            )
            let envelope = try validateResponse(response, for: invocation.operation, target: invocation.target)
            guard envelope.id == requestID else {
                throw CommandError.responseIDMismatch
            }
            writeStdout(response)
            return envelope.ok ? EXIT_SUCCESS : EXIT_FAILURE
        } catch let error as CommandError {
            writeError(error.localizedDescription)
            return exitCode(for: error)
        } catch {
            writeError(error.localizedDescription)
            return EX_SOFTWARE
        }
    }

    private static func parse(arguments: [String]) throws -> Invocation {
        guard arguments.first == "ota",
              arguments.count >= 2,
              let operation = Operation(rawValue: arguments[1]) else {
            throw CommandError.usage(usage)
        }

        var imagePath: String?
        var target: DeviceFirmwareTarget?
        var manifestPath: String?
        var socketPath: String?
        var index = 2
        while index < arguments.count {
            let flag = arguments[index]
            guard ["--image", "--socket-path", "--target", "--manifest"].contains(flag),
                  arguments.indices.contains(index + 1) else {
                throw CommandError.usage(usage)
            }
            let value = arguments[index + 1]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !value.hasPrefix("--") else {
                throw CommandError.usage(usage)
            }
            if flag == "--target" {
                guard target == nil, let parsed = DeviceFirmwareTarget(rawValue: value) else { throw CommandError.usage(usage) }
                target = parsed
            } else if flag == "--manifest" {
                guard manifestPath == nil, value.hasPrefix("/"), value.utf8.count <= maximumImagePathBytes else {
                    throw CommandError.usage(usage)
                }
                manifestPath = value
            } else if flag == "--image" {
                guard imagePath == nil else { throw CommandError.usage(usage) }
                imagePath = value
            } else {
                guard socketPath == nil else { throw CommandError.usage(usage) }
                socketPath = value
            }
            index += 2
        }

        if operation.requiresImage {
            // preflight / install always name their image: the app holds no firmware of its own to fall back to.
            guard let imagePath, imagePath.hasPrefix("/"), imagePath.utf8.count <= maximumImagePathBytes else {
                throw CommandError.usage(usage)
            }
        } else if imagePath != nil {
            throw CommandError.usage(usage)
        }
        if target != nil {
            guard !operation.isWorkflow, operation != .restart, operation != .txusb else { throw CommandError.usage(usage) }
        }
        if manifestPath != nil {
            guard operation.requiresImage else { throw CommandError.usage(usage) }
        }
        let resolvedSocketPath = socketPath ?? defaultSocketPath()
        guard resolvedSocketPath.hasPrefix("/") else {
            throw CommandError.usage(usage)
        }
        return Invocation(
            operation: operation,
            imagePath: imagePath,
            target: target,
            manifestPath: manifestPath,
            socketPath: resolvedSocketPath
        )
    }

    private static func controlCommand(
        for operation: Operation
    ) -> ScreenFirmwareUpdateControlCommand {
        switch operation {
        case .workflowStatus: .workflowStatus
        case .cancelWaiting: .cancelWaiting
        case .workflowReconcile: .workflowReconcile
        case .resetFailed: .resetFailed
        case .status:
            .status
        case .txusb:
            .txusb
        case .inspect:
            .inspect
        case .restart:
            .restart
        case .preflight:
            .preflight
        case .install:
            .install
        case .reconcile:
            .reconcile
        }
    }

    private static func validateResponse(
        _ data: Data,
        for operation: Operation,
        target: DeviceFirmwareTarget?
    ) throws -> ScreenFirmwareUpdateControlResponse {
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw CommandError.malformedResponse
        }
        guard let object = value as? [String: Any],
              Set(object.keys).isSubset(of: [
                "version", "id", "ok", "snapshot", "image", "activation",
                "confirmation", "inspection", "diagnostics", "error", "deviceSnapshot", "workflowSnapshot", "hallSnapshot",
              ]) else {
            throw CommandError.malformedResponse
        }
        let response: ScreenFirmwareUpdateControlResponse
        do {
            response = try JSONDecoder().decode(
                ScreenFirmwareUpdateControlResponse.self,
                from: data
            )
        } catch {
            throw CommandError.malformedResponse
        }
        guard response.version == ScreenFirmwareUpdateControlRequest.currentVersion else {
            throw CommandError.responseVersionMismatch(response.version)
        }
        if operation.isWorkflow {
            guard response.id != nil, response.snapshot == nil, response.deviceSnapshot == nil,
                  response.ok ? (response.error == nil && response.workflowSnapshot != nil) : response.error != nil else {
                throw CommandError.malformedResponse
            }
            return response
        }
        if let target {
            guard response.id != nil, response.snapshot == nil else { throw CommandError.malformedResponse }
            if response.ok {
                guard response.error == nil, let device = response.deviceSnapshot,
                      operation == .status || device.target == target else { throw CommandError.malformedResponse }
                if operation == .install || operation == .reconcile {
                    guard device.phase == .succeeded else { throw CommandError.malformedResponse }
                }
                if operation == .preflight && device.image == nil { throw CommandError.malformedResponse }
            } else if response.error == nil { throw CommandError.malformedResponse }
            return response
        }
        guard response.id != nil, response.snapshot != nil else {
            throw CommandError.malformedResponse
        }
        if response.ok {
            guard response.error == nil else { throw CommandError.malformedResponse }
            switch operation {
            case .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
                throw CommandError.malformedResponse
            case .status, .restart:
                guard response.image == nil,
                      response.activation == nil,
                      response.confirmation == nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            case .txusb:
                guard response.diagnostics?.isEmpty == false else {
                    throw CommandError.malformedResponse
                }
            case .inspect:
                guard response.image == nil,
                      response.activation == nil,
                      response.confirmation == nil,
                      response.inspection != nil else {
                    throw CommandError.malformedResponse
                }
            case .preflight:
                guard response.image != nil,
                      response.activation == nil,
                      response.confirmation == nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            case .install:
                guard response.image != nil,
                      response.activation != nil,
                      response.confirmation != nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            case .reconcile:
                guard response.image == nil,
                      response.activation == nil,
                      response.confirmation != nil,
                      response.inspection == nil else {
                    throw CommandError.malformedResponse
                }
            }
        } else {
            guard response.error != nil,
                  response.image == nil,
                  response.activation == nil,
                  response.confirmation == nil,
                  response.inspection == nil else {
                throw CommandError.malformedResponse
            }
        }
        return response
    }

    private static func defaultSocketPath() -> String {
        DeviceBridgeAppSupport.runtimeSocketPath("screen-ota.sock")
    }

    private static func writeStdout(_ data: Data) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
    }

    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data("slashvibe-device-bridge ota: \(message)\n".utf8))
    }

    private static func exitCode(for error: CommandError) -> Int32 {
        switch error {
        case .usage:
            EX_USAGE
        case .connectionFailed, .unsafeSocketPath, .socketPathTooLong, .peerValidationFailed:
            EX_UNAVAILABLE
        case .requestEncodingFailed, .requestWriteFailed,
             .responseTimedOut, .responseTooLarge, .malformedResponse,
             .responseVersionMismatch, .responseIDMismatch:
            EX_PROTOCOL
        }
    }

    private static let usage = """
    usage: slashvibe-device-bridge ota <workflow-status|cancel-waiting|workflow-reconcile|reset-failed> [--socket-path <absolute-path>]
           slashvibe-device-bridge ota <status|inspect|reconcile> --target <p4|tx|rx> [--socket-path <absolute-path>]
           slashvibe-device-bridge ota <preflight|install> --target <p4|tx|rx> --image <absolute-bin>
             [--manifest <absolute-json>] [--socket-path <absolute-path>]
           slashvibe-device-bridge ota txusb [--socket-path <absolute-path>]
           slashvibe-device-bridge ota status [--socket-path <absolute-path>]
           slashvibe-device-bridge ota inspect [--socket-path <absolute-path>]
           slashvibe-device-bridge ota restart [--socket-path <absolute-path>]
           slashvibe-device-bridge ota preflight --image <absolute-bin> [--manifest <absolute-json>] [--socket-path <absolute-path>]
           slashvibe-device-bridge ota install --image <absolute-bin> [--manifest <absolute-json>] [--socket-path <absolute-path>]
           slashvibe-device-bridge ota reconcile [--socket-path <absolute-path>]
    """
}
