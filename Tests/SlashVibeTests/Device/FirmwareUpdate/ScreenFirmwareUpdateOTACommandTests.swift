import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceRuntimeCore

@Suite(.serialized)
struct ScreenFirmwareUpdateOTACommandTests {
    @Test(arguments: ["query", "start", "cancel", "status"])
    func hallCommandsUseOnlyAppSocket(_ command: String) async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            var snapshot = WirelessHallCalibrationSnapshot()
            snapshot.phase = command == "start" ? .succeeded : command == "cancel" ? .cancelled : .idle
            snapshot.observation = .init(state: .ready, result: .ok, calibrated: true, sampleValid: true, position: .closed)
            return try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(id: request.id, ok: true, snapshot: nil, hallSnapshot: snapshot))
        }
        let result = try runHelper(arguments: ["hall", command, "--socket-path", fixture.socketURL.path])
        let request = try await requestTask.value
        #expect(request.command.rawValue == "hall-" + command)
        #expect(result.exitCode == EXIT_SUCCESS)
        let response = try JSONDecoder().decode(ScreenFirmwareUpdateControlResponse.self, from: result.stdout)
        #expect(response.hallSnapshot?.observation?.calibrated == true)
    }

    struct CommandCase: Sendable {
        let arguments: [String]
        let command: ScreenFirmwareUpdateControlCommand
        let path: String?
        var assetsPath: String? = nil
    }

    @Test(arguments: [
        CommandCase(arguments: ["status"], command: .status, path: nil),
        CommandCase(arguments: ["inspect"], command: .inspect, path: nil),
        CommandCase(arguments: ["restart"], command: .restart, path: nil),
        CommandCase(arguments: ["txusb"], command: .txusb, path: nil),
        CommandCase(
            arguments: ["preflight", "--image", "/tmp/screen.bin"],
            command: .preflight,
            path: "/tmp/screen.bin"
        ),
        CommandCase(
            arguments: ["install", "--image", "/tmp/screen.bin"],
            command: .install,
            path: "/tmp/screen.bin"
        ),
        CommandCase(arguments: ["reconcile"], command: .reconcile, path: nil),
        CommandCase(arguments: ["preflight", "--image", "/tmp/screen.bin", "--assets", "/tmp/ui_assets.bin"],
                    command: .preflight, path: "/tmp/screen.bin", assetsPath: "/tmp/ui_assets.bin"),
        CommandCase(arguments: ["install", "--image", "/tmp/screen.bin", "--assets", "/tmp/ui_assets.bin"],
                    command: .install, path: "/tmp/screen.bin", assetsPath: "/tmp/ui_assets.bin"),
    ])
    func routesEachCommandThroughThePrivateAppSocket(testCase: CommandCase) async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            try JSONEncoder().encode(successfulResponse(for: request))
        }

        let result = try runHelper(
            arguments: ["ota"] + testCase.arguments + [
                "--socket-path", fixture.socketURL.path,
            ]
        )
        let request = try await requestTask.value

        #expect(result.exitCode == EXIT_SUCCESS)
        #expect(result.stderr.isEmpty)
        #expect(request.version == ScreenFirmwareUpdateControlRequest.currentVersion)
        #expect(request.command == testCase.command)
        #expect(request.path == testCase.path)
        #expect(request.assetsPath == testCase.assetsPath)
        let response = try JSONDecoder().decode(
            ScreenFirmwareUpdateControlResponse.self,
            from: result.stdout
        )
        #expect(response.id == request.id)
        #expect(response.ok)
    }

    @Test(arguments: [DeviceFirmwareTarget.p4, .tx, .rx])
    func deviceTargetUsesTypedRequestAndSnapshot(target: DeviceFirmwareTarget) async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            var snapshot = DeviceFirmwareUpdateSnapshot(target: target, phase: .succeeded, operationID: UUID())
            snapshot.image = .init(target: target, productID: target == .p4 ? "lvgl_demo_v9" : "AC710TX",
                version: "1.2.3.4", revision: target == .p4 ? nil : 0x01020304, byteCount: 192, sha256: String(repeating: "a", count: 64))
            if target != .p4 {
                snapshot.observation = .init(state: 0, detail: 0, nextOffset: 0, maximumChunkSize: 192, revision: 0x01020304)
            }
            return try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(id: request.id,
                ok: true, snapshot: nil, deviceSnapshot: snapshot))
        }
        var arguments = ["ota", "install", "--target", target.rawValue, "--image", "/tmp/update.bin"]
        if target != .p4 { arguments += ["--manifest", "/tmp/update.json"] }
        let result = try runHelper(arguments: arguments + ["--socket-path", fixture.socketURL.path])
        let request = try await requestTask.value
        #expect(result.exitCode == EXIT_SUCCESS)
        #expect(request.target == target)
        #expect(request.manifestPath == (target == .p4 ? nil : "/tmp/update.json"))
        let response = try JSONDecoder().decode(ScreenFirmwareUpdateControlResponse.self, from: result.stdout)
        #expect(response.deviceSnapshot?.phase == .succeeded)
        #expect(response.deviceSnapshot?.target == target)
    }

    @Test
    func reconcileUsesExistingSingleDeviceWorkflow() async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(id: request.id, ok: true,
                snapshot: nil, deviceSnapshot: .init(target: .rx, phase: .succeeded)))
        }
        let result = try runHelper(arguments: ["ota", "reconcile", "--target", "rx",
            "--socket-path", fixture.socketURL.path])
        #expect(result.exitCode == EXIT_SUCCESS)
        #expect(try await requestTask.value.command == .reconcile)
    }

    @Test(arguments: ["preflight", "install"])
    func noImagePathSelectsBundledFirmware(command: String) async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            let metadata = DeviceFirmwareImageMetadata(target: .rx, productID: "AC710RX", version: "1.0.0.36",
                revision: 16777252, byteCount: 318616, sha256: String(repeating: "a", count: 64))
            return try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(id: request.id, ok: true,
                snapshot: nil, deviceSnapshot: .init(target: .rx, phase: .succeeded, image: metadata)))
        }
        let result = try runHelper(arguments: ["ota", command, "--target", "rx", "--socket-path", fixture.socketURL.path])
        let request = try await requestTask.value
        #expect(result.exitCode == EXIT_SUCCESS)
        #expect(request.target == .rx && request.path == nil && request.manifestPath == nil)
    }

    @Test(arguments: ["update", "workflow-status", "cancel-waiting", "workflow-reconcile", "reset-failed"])
    func workflowCommandsUseOneTypedBatchSnapshot(command: String) async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            var snapshot = DeviceFirmwareWorkflowSnapshot()
            snapshot.plannedTargets = [.rx]
            snapshot.phase = .waitingForController
            return try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(id: request.id, ok: true,
                snapshot: nil, workflowSnapshot: snapshot))
        }
        let result = try runHelper(arguments: ["ota", command, "--socket-path", fixture.socketURL.path])
        let request = try await requestTask.value
        #expect(request.command.rawValue == command)
        #expect(result.exitCode == EXIT_SUCCESS)
        let response = try JSONDecoder().decode(ScreenFirmwareUpdateControlResponse.self, from: result.stdout)
        #expect(response.workflowSnapshot?.phase == .waitingForController)
        #expect(response.workflowSnapshot?.plannedTargets == [.rx])
    }

    @Test(arguments: ["query", "arm", "cancel", "status"])
    func shippingCommandsReachTheAppSocket(_ value: String) async throws {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("svcmd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("screen-debug.sock")
        let recorder = DebugRequestRecorder()
        let server = ScreenDebugControlServer(socketURL: socket,
            lockURL: directory.appendingPathComponent("screen-debug.lock"), handler: { request in
                await recorder.record(request)
                return .init(id: request.id, ok: true)
            })
        try await server.start()
        defer { Task { await server.stop() } }
        let result = try runHelper(arguments: ["debug", "screen", "shipping",
                                               value, "--socket-path", socket.path])
        #expect(result.exitCode == EXIT_SUCCESS)
        let request = try #require(await recorder.request)
        #expect(request.command == .shipping)
        #expect(request.shipping?.rawValue == value)
        await server.stop()
    }

    @Test(arguments: ["input", "version", "health"])
    func debugInputAndReadQueriesUseDedicatedSocketAndTypedRequest(_ command: String) async throws {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("svdbgcli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("screen-debug.sock")
        let recorder = DebugRequestRecorder()
        let server = ScreenDebugControlServer(
            socketURL: socket,
            lockURL: directory.appendingPathComponent("screen-debug.lock"),
            handler: { request in
                await recorder.record(request)
                return ScreenDebugControlResponse(id: request.id, ok: true)
            }
        )
        try await server.start()
        defer { Task { await server.stop() } }

        let arguments = ["debug", "screen", command] + (command == "input" ? ["switchBoardNext"] : [])
        let result = try runHelper(arguments: arguments + ["--socket-path", socket.path])

        #expect(result.exitCode == EXIT_SUCCESS)
        #expect(await recorder.request?.command == ScreenDebugCommand(rawValue: command))
        #expect(await recorder.request?.input == (command == "input" ? .switchBoardNext : nil))
        await server.stop()
    }

    @Test
    func remoteBusinessFailurePreservesResponseAndReturnsFailure() async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve { request in
            try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
                id: request.id,
                ok: false,
                snapshot: .idle,
                error: ScreenFirmwareUpdateControlError(
                    code: "image_preflight_failed",
                    message: "wrong image"
                )
            ))
        }

        let result = try runHelper(arguments: [
            "ota", "preflight",
            "--image", "/tmp/wrong.bin",
            "--socket-path", fixture.socketURL.path,
        ])
        let request = try await requestTask.value

        #expect(result.exitCode == EXIT_FAILURE)
        #expect(result.stderr.isEmpty)
        let response = try JSONDecoder().decode(
            ScreenFirmwareUpdateControlResponse.self,
            from: result.stdout
        )
        #expect(response.id == request.id)
        #expect(response.error?.code == "image_preflight_failed")
    }

    /// A response that cannot prove its identity (version, request number) or violates the command convention fails closed in every case: non-zero exit, nothing written to stdout.
    @Test(arguments: failClosedResponseCases)
    func unauthenticatedOrMalformedResponsesFailClosedWithoutStdout(
        testCase: FailClosedResponseCase
    ) async throws {
        let fixture = try OTACommandServerFixture()
        defer { fixture.remove() }
        let requestTask = fixture.serve(response: testCase.response)

        let result = try runHelper(arguments: ["ota"] + testCase.arguments + [
            "--socket-path", fixture.socketURL.path,
        ])
        _ = try await requestTask.value

        #expect(result.exitCode == EX_PROTOCOL)
        #expect(result.stdout.isEmpty)
        if let stderrContains = testCase.stderrContains {
            #expect(result.stderrString.contains(stderrContains))
        }
    }

    @Test
    func stalledPeerCannotBypassRequestWriteDeadline() async throws {
        let fixture = try OTACommandServerFixture(receiveBufferSize: 1_024)
        defer { fixture.remove() }
        let accepted = fixture.acceptWithoutReading(for: 6)
        let largePath = "/" + String(repeating: "a", count: 32 * 1024 - 1)
        let started = DispatchTime.now().uptimeNanoseconds

        let result = try runHelper(arguments: [
            "ota", "install", "--image", largePath,
            "--socket-path", fixture.socketURL.path,
        ])
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        await accepted.value

        #expect(result.exitCode == EX_PROTOCOL)
        #expect(result.stdout.isEmpty)
        #expect(result.stderrString.contains("Cannot send the Screen OTA request"))
        #expect(elapsed < 5.75)
    }

    /// Calls with invalid arguments are rejected before touching the socket: usage error, empty stdout.
    @Test(arguments: [
        ["ota"],
        ["ota", "unknown"],
        ["ota", "status", "--image", "/tmp/screen.bin"],
        ["ota", "preflight"],
        ["ota", "install", "--image", "relative.bin"],
        ["ota", "reconcile", "--unexpected", "value"],
        ["debug", "screen", "shipping"],
        ["debug", "screen", "shipping", "toggle"],
        ["input"],
        ["input", "unknown"],
        ["input", "pushToTalkPressed"],
        ["input", "switchBoardNext", "--image", "/tmp/screen.bin"],
        ["ota", "install", "--target", "rx", "--image", "/tmp/a.bin", "--assets", "/tmp/a.pack"],
        ["ota", "install", "--target", "p4", "--image", "/tmp/a.bin", "--manifest", "/tmp/a.json"],
        ["ota", "status", "--target", "tx", "--manifest", "/tmp/a.json"],
        ["ota", "install", "--target", "rx", "--manifest", "/tmp/a.json"],
        ["ota", "install", "--target", "p4", "--assets", "/tmp/a.pack"],
        ["ota", "restart", "--target", "rx"],
        ["ota", "inspect", "--target", "unknown"],
    ])
    func invalidArgumentsFailBeforeSocketAccess(arguments: [String]) throws {
        let result = try runHelper(arguments: arguments)
        #expect(result.exitCode == EX_USAGE)
        #expect(result.stdout.isEmpty)
        #expect(result.stderrString.contains("usage: slashvibe-device-bridge"))
    }

    @Test
    func nonSocketPathIsRejectedWithoutOpeningIt() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-ota-cli-path-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let path = directory.appendingPathComponent("screen-ota.sock")
        try Data("do-not-open".utf8).write(to: path)

        let result = try runHelper(arguments: [
            "ota", "status", "--socket-path", path.path,
        ])

        #expect(result.exitCode == EX_UNAVAILABLE)
        #expect(try Data(contentsOf: path) == Data("do-not-open".utf8))
    }

    @Test
    func overPermissiveSocketAndParentModesAreRejected() throws {
        let socketFixture = try OTACommandServerFixture()
        defer { socketFixture.remove() }
        #expect(chmod(socketFixture.socketURL.path, 0o660) == 0)

        let socketResult = try runHelper(arguments: [
            "ota", "status", "--socket-path", socketFixture.socketURL.path,
        ])

        #expect(socketResult.exitCode == EX_UNAVAILABLE)
        #expect(socketResult.stdout.isEmpty)

        let parentFixture = try OTACommandServerFixture()
        defer { parentFixture.remove() }
        #expect(chmod(parentFixture.directory.path, 0o755) == 0)

        let parentResult = try runHelper(arguments: [
            "ota", "status", "--socket-path", parentFixture.socketURL.path,
        ])

        #expect(parentResult.exitCode == EX_UNAVAILABLE)
        #expect(parentResult.stdout.isEmpty)
    }

}

actor DebugRequestRecorder {
    private(set) var request: ScreenDebugControlRequest?
    func record(_ request: ScreenDebugControlRequest) { self.request = request }
}

/// Fail-closed response table: one malformed or forged response per row; rows differ only in payload and in the stderr fragment that row asserts.
struct FailClosedResponseCase: Sendable {
    let arguments: [String]
    /// `nil` means the original case asserted only the exit code and empty stdout: these two rows are rejected at the read layer and never reach decode validation.
    let stderrContains: String?
    let response: @Sendable (ScreenFirmwareUpdateControlRequest) throws -> Data

    init(
        arguments: [String],
        stderrContains: String?,
        response: @escaping @Sendable (
            ScreenFirmwareUpdateControlRequest
        ) throws -> Data
    ) {
        self.arguments = arguments
        self.stderrContains = stderrContains
        self.response = response
    }
}

private let failClosedResponseCases: [FailClosedResponseCase] = [
    // Response number does not match the current request.
    .init(arguments: ["status"], stderrContains: "does not match the current request") { _ in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            id: UUID(),
            ok: true,
            snapshot: .idle
        ))
    },
    // Response version is higher than locally supported.
    .init(arguments: ["status"], stderrContains: "Unsupported Screen OTA response version") { request in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            version: ScreenFirmwareUpdateControlRequest.currentVersion + 1,
            id: request.id,
            ok: true,
            snapshot: .idle
        ))
    },
    // Non-JSON payload.
    .init(arguments: ["status"], stderrContains: nil) { _ in
        Data("not-json".utf8)
    },
    // Payload exceeds the local response limit.
    .init(arguments: ["status"], stderrContains: nil) { _ in
        Data(repeating: 0x41, count: 256 * 1024 + 1)
    },
    // Schema-level malformation: snapshot is not an object / unknown key present / snapshot field missing / ok=false yet carrying a snapshot.
    .init(arguments: ["status"], stderrContains: "malformed response") { request in
        try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "id": request.id.uuidString,
            "ok": true,
            "snapshot": 17,
        ])
    },
    .init(arguments: ["status"], stderrContains: "malformed response") { request in
        try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "id": request.id.uuidString,
            "ok": true,
            "snapshot": ["phase": "idle"],
            "unexpected": true,
        ])
    },
    .init(arguments: ["status"], stderrContains: "malformed response") { request in
        try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "id": request.id.uuidString,
            "ok": true,
        ])
    },
    .init(arguments: ["status"], stderrContains: "malformed response") { request in
        try JSONSerialization.data(withJSONObject: [
            "version": 1,
            "id": request.id.uuidString,
            "ok": false,
            "snapshot": [
                "phase": "idle",
                "image": NSNull(),
                "progress": NSNull(),
                "targetPartition": NSNull(),
                "failure": NSNull(),
            ],
        ])
    },
    // Payload combinations that violate the command convention: status carries the image / preflight lacks the image /
    // install lacks confirmation / reconcile lacks confirmation / ok=false carries the image.
    .init(arguments: ["status"], stderrContains: "malformed response") { request in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            image: otaImageMetadata()
        ))
    },
    .init(arguments: ["preflight", "--image", "/tmp/screen.bin"], stderrContains: "malformed response") { request in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle
        ))
    },
    .init(arguments: ["install", "--image", "/tmp/screen.bin"], stderrContains: "malformed response") { request in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            image: otaImageMetadata(),
            activation: otaActivationRecord()
        ))
    },
    .init(arguments: ["reconcile"], stderrContains: "malformed response") { request in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle
        ))
    },
    .init(arguments: ["status"], stderrContains: "malformed response") { request in
        try JSONEncoder().encode(ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: false,
            snapshot: .idle,
            image: otaImageMetadata(),
            error: .init(code: "internal_error", message: "failed")
        ))
    },
]

private func successfulResponse(
    for request: ScreenFirmwareUpdateControlRequest
) -> ScreenFirmwareUpdateControlResponse {
    return switch request.command {
    case .hallQuery, .hallStart, .hallCancel, .hallStatus, .hallRange, .hallStream, .hallLED, .hallCapture, .hallCaptureStop, .hallLabel:
        .init(id: request.id, ok: true, snapshot: nil, hallSnapshot: .init())
    case .update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
        .init(id: request.id, ok: true, snapshot: nil, workflowSnapshot: .init())
    case .status, .restart:
        ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle
        )
    case .txusb:
        ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            diagnostics: ["SVDBG:TXUSB STATUS present=1"]
        )
    case .inspect:
        ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            inspection: otaDeviceInspection()
        )
    case .preflight:
        ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            image: otaImageMetadata()
        )
    case .install:
        ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            image: otaImageMetadata(),
            activation: otaActivationRecord(),
            confirmation: otaActivationConfirmation()
        )
    case .reconcile:
        ScreenFirmwareUpdateControlResponse(
            id: request.id,
            ok: true,
            snapshot: .idle,
            confirmation: otaActivationConfirmation()
        )
    }
}

private func otaDeviceInspection() -> ScreenFirmwareDeviceInspection {
    ScreenFirmwareDeviceInspection(
        observation: otaDeviceObservation(),
        deviceIdentity: nil,
        endpointStatus: .ready
    )
}

private func otaDeviceObservation() -> ScreenFirmwareDeviceObservation {
    ScreenFirmwareDeviceObservation(
        bindingGeneration: .init(rawValue: 7),
        applicationName: "lvgl_demo_v9",
        version: "0.1.79",
        runningPartition: "ota_1",
        configuredPartition: "ota_1",
        health: .init(state: "valid", pendingVerify: false)
    )
}

private func otaImageMetadata() -> ScreenFirmwareImageMetadata {
    ScreenFirmwareImageMetadata(
        url: URL(fileURLWithPath: "/tmp/lvgl_demo_v9.bin"),
        displayName: "lvgl_demo_v9.bin",
        projectName: "lvgl_demo_v9",
        version: "0.1.79",
        buildDate: "Aug 13 2026 16:32:02",
        byteCount: 192,
        sha256: String(repeating: "ab", count: 32)
    )
}

private func otaActivationRecord() -> ScreenFirmwareActivationRecord {
    ScreenFirmwareActivationRecord(
        operationID: UUID(uuidString: "768B6C67-00B4-477E-8051-E662686AE1EA")!,
        imageSHA256: String(repeating: "ab", count: 32),
        imageProjectName: "lvgl_demo_v9",
        imageVersion: "0.1.79",
        imageByteCount: 192,
        targetPartition: "ota_1",
        createdAt: Date(timeIntervalSince1970: 100)
    )
}

private func otaActivationConfirmation() -> ScreenFirmwareActivationConfirmation {
    ScreenFirmwareActivationConfirmation(
        operationID: otaActivationRecord().operationID,
        observation: ScreenFirmwareDeviceObservation(
            bindingGeneration: .init(rawValue: 7),
            applicationName: "lvgl_demo_v9",
            version: "0.1.79",
            runningPartition: "ota_1",
            configuredPartition: "ota_1",
            health: .init(state: "valid", pendingVerify: false)
        )
    )
}

private struct HelperProcessResult {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data

    var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

private func runHelper(arguments: [String]) throws -> HelperProcessResult {
    try runHelper(at: helperURL(), arguments: arguments)
}

private func helperURL() -> URL {
    Bundle.main.bundleURL
        .appendingPathComponent("Contents", isDirectory: true)
        .appendingPathComponent("Resources", isDirectory: true)
        .appendingPathComponent("Helpers", isDirectory: true)
        .appendingPathComponent("slashvibe-device-bridge", isDirectory: false)
}

private func runHelper(at executableURL: URL, arguments: [String]) throws -> HelperProcessResult {
    guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
        throw OTACommandTestError.helperUnavailable(executableURL.path)
    }

    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    process.standardInput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return HelperProcessResult(
        exitCode: process.terminationStatus,
        stdout: stdout.fileHandleForReading.readDataToEndOfFile(),
        stderr: stderr.fileHandleForReading.readDataToEndOfFile()
    )
}

private final class OTACommandServerFixture: @unchecked Sendable {
    let directory: URL
    let socketURL: URL
    private var listener: Int32

    init(receiveBufferSize: Int32? = nil) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-ota-cli-\(UUID().uuidString.prefix(8))")
        socketURL = directory.appendingPathComponent("screen-ota.sock")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard chmod(directory.path, 0o700) == 0 else {
            throw OTACommandTestError.system(errno)
        }

        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw OTACommandTestError.system(errno) }
        do {
            if var receiveBufferSize {
                guard setsockopt(
                    listener,
                    SOL_SOCKET,
                    SO_RCVBUF,
                    &receiveBufferSize,
                    socklen_t(MemoryLayout<Int32>.size)
                ) == 0 else {
                    throw OTACommandTestError.system(errno)
                }
            }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
            guard socketURL.path.utf8.count < pathCapacity else {
                throw OTACommandTestError.pathTooLong
            }
            _ = socketURL.path.withCString { source in
                strncpy(&address.sun_path.0, source, pathCapacity - 1)
            }
            let bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindResult == 0,
                  chmod(socketURL.path, 0o600) == 0,
                  listen(listener, 1) == 0 else {
                throw OTACommandTestError.system(errno)
            }
        } catch {
            Darwin.close(listener)
            throw error
        }
    }

    func serve(
        response: @escaping @Sendable (ScreenFirmwareUpdateControlRequest) throws -> Data
    ) -> Task<ScreenFirmwareUpdateControlRequest, Error> {
        let listener = listener
        return Task.detached {
            var pollDescriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&pollDescriptor, 1, 5_000) > 0 else {
                throw OTACommandTestError.system(ETIMEDOUT)
            }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { throw OTACommandTestError.system(errno) }
            defer { Darwin.close(client) }
            let requestData = try readLine(from: client, maximumBytes: 64 * 1024)
            let request = try JSONDecoder().decode(
                ScreenFirmwareUpdateControlRequest.self,
                from: requestData
            )
            var responseData = try response(request)
            responseData.append(0x0A)
            try writeAll(responseData, to: client)
            return request
        }
    }

    func acceptWithoutReading(for seconds: TimeInterval) -> Task<Void, Never> {
        let listener = listener
        return Task.detached {
            var pollDescriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&pollDescriptor, 1, 5_000) > 0 else { return }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            defer { Darwin.close(client) }
            try? await Task.sleep(for: .seconds(seconds))
        }
    }

    func remove() {
        if listener >= 0 {
            Darwin.close(listener)
            listener = -1
        }
        try? FileManager.default.removeItem(at: directory)
    }

    deinit {
        remove()
    }
}

private func readLine(from descriptor: Int32, maximumBytes: Int) throws -> Data {
    var result = Data()
    var byte: UInt8 = 0
    while result.count <= maximumBytes {
        let count = Darwin.read(descriptor, &byte, 1)
        if count == 1 {
            if byte == 0x0A { return result }
            result.append(byte)
        } else if count < 0, errno == EINTR {
            continue
        } else {
            throw OTACommandTestError.system(count == 0 ? ECONNRESET : errno)
        }
    }
    throw OTACommandTestError.requestTooLarge
}

private func writeAll(_ data: Data, to descriptor: Int32) throws {
    try data.withUnsafeBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(
                descriptor,
                baseAddress.advanced(by: offset),
                bytes.count - offset
            )
            if count > 0 {
                offset += count
            } else if count < 0, errno == EINTR {
                continue
            } else if errno == EPIPE || errno == ECONNRESET {
                return
            } else {
                throw OTACommandTestError.system(errno)
            }
        }
    }
}

private enum OTACommandTestError: Error {
    case helperUnavailable(String)
    case pathTooLong
    case requestTooLarge
    case system(Int32)
}
