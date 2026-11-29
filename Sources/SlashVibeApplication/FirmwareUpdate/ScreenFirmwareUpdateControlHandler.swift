import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public enum ScreenFirmwareUpdateControlHandlerError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedVersion(Int)
    case pathNotAllowed(ScreenFirmwareUpdateControlCommand)
    case pathRequired(ScreenFirmwareUpdateControlCommand)
    case txUSBDiagnosticsUnavailable
    case imageSelectionBlocked

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            "Unsupported Screen firmware control version \(version)."
        case .pathNotAllowed(let command):
            "Command \(command.rawValue) does not accept an image path."
        case .pathRequired(let command):
            "Command \(command.rawValue) requires an absolute image path."
        case .txUSBDiagnosticsUnavailable:
            "TX USB diagnostics are unavailable."
        case .imageSelectionBlocked:
            "A Screen firmware activation must be reconciled before selecting another image."
        }
    }
}

public actor ScreenFirmwareUpdateControlHandler {
    private let hallCoordinator: WirelessHallCalibrationCoordinator?
    private let workflowCoordinator: DeviceFirmwareWorkflowCoordinator?
    private let deviceCoordinator: DeviceFirmwareUpdateCoordinator?
    private let coordinator: ScreenFirmwareUpdateCoordinator
    private let inspectTXUSB: @Sendable () async throws -> [String]
    private let imageInspector: any ScreenFirmwareImageInspector
    private let assetsInspector: (any ScreenUIAssetInspector)?

    public init(
        coordinator: ScreenFirmwareUpdateCoordinator,
        hallCoordinator: WirelessHallCalibrationCoordinator? = nil,
        deviceCoordinator: DeviceFirmwareUpdateCoordinator? = nil,
        workflowCoordinator: DeviceFirmwareWorkflowCoordinator? = nil,
        imageInspector: any ScreenFirmwareImageInspector,
        assetsInspector: (any ScreenUIAssetInspector)? = nil,
        inspectTXUSB: @escaping @Sendable () async throws -> [String] = {
            throw ScreenFirmwareUpdateControlHandlerError.txUSBDiagnosticsUnavailable
        }
    ) {
        self.hallCoordinator = hallCoordinator
        self.workflowCoordinator = workflowCoordinator
        self.deviceCoordinator = deviceCoordinator
        self.inspectTXUSB = inspectTXUSB
        self.coordinator = coordinator
        self.imageInspector = imageInspector
        self.assetsInspector = assetsInspector
    }

    public func handle(
        _ request: ScreenFirmwareUpdateControlRequest
    ) async -> ScreenFirmwareUpdateControlResponse {
        do {
            guard request.version == ScreenFirmwareUpdateControlRequest.currentVersion else {
                throw ScreenFirmwareUpdateControlHandlerError.unsupportedVersion(request.version)
            }

            if [.hallQuery, .hallStart, .hallCancel, .hallStatus, .hallRange, .hallStream, .hallLED, .hallCapture, .hallCaptureStop, .hallLabel].contains(request.command) {
                return await handleHall(request)
            }
            if [.update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed].contains(request.command) {
                return await handleWorkflow(request)
            }
            if request.target != nil { return await handleDevice(request) }
            guard request.manifestPath == nil else {
                throw DeviceFirmwareUpdateError.invalidRequest("Microphone options require an explicit target.")
            }
            switch request.command {
            case .hallQuery, .hallStart, .hallCancel, .hallStatus, .hallRange, .hallStream, .hallLED, .hallCapture, .hallCaptureStop, .hallLabel, .update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
                throw DeviceFirmwareUpdateError.invalidRequest("Use the workflow control path.")
            case .status:
                try rejectPath(in: request)
                let snapshot = await coordinator.refreshActivationStatus()
                return success(id: request.id, snapshot: snapshot)

            case .txusb:
                try rejectPath(in: request)
                let diagnostics = try await coordinator.withPeripheralMaintenance { [inspectTXUSB] in
                    try await inspectTXUSB()
                }
                return ScreenFirmwareUpdateControlResponse(
                    id: request.id,
                    ok: true,
                    snapshot: await coordinator.snapshot(),
                    diagnostics: diagnostics
                )

            case .inspect:
                try rejectPath(in: request)
                let inspection = try await coordinator.inspectCurrentDevice()
                return success(
                    id: request.id,
                    snapshot: await coordinator.snapshot(),
                    inspection: inspection
                )

            case .restart:
                try rejectPath(in: request)
                try await coordinator.restartCurrentDevice()
                return success(id: request.id, snapshot: await coordinator.snapshot())

            case .preflight:
                try await requireImageSelectionAvailable()
                let artifact = try inspectImage(for: request)
                let assets = try inspectAssets(for: request, image: artifact)
                let snapshot = await coordinator.snapshot()
                guard snapshot.allowsImageSelection else {
                    throw ScreenFirmwareUpdateControlHandlerError.imageSelectionBlocked
                }
                return success(
                    id: request.id,
                    snapshot: snapshot,
                    image: artifact.metadata,
                    resources: assets?.metadata
                )

            case .install:
                try await requireImageSelectionAvailable()
                let artifact = try inspectImage(for: request)
                let assets = try inspectAssets(for: request, image: artifact)
                let result = try await coordinator.installAndActivate(image: artifact, assets: assets)
                let snapshot = await coordinator.snapshot()
                return success(
                    id: request.id,
                    snapshot: snapshot,
                    image: artifact.metadata,
                    activation: result.activation,
                    confirmation: result.confirmation,
                    resources: assets?.metadata
                )

            case .reconcile:
                try rejectPath(in: request)
                let confirmation = try await coordinator.reconcileCurrentDevice()
                let snapshot = await coordinator.snapshot()
                return success(
                    id: request.id,
                    snapshot: snapshot,
                    confirmation: confirmation
                )
            }
        } catch {
            return ScreenFirmwareUpdateControlResponse(
                id: request.id,
                ok: false,
                snapshot: await coordinator.snapshot(),
                error: ScreenFirmwareUpdateControlError(
                    code: Self.errorCode(for: error),
                    message: error.localizedDescription
                )
            )
        }
    }

    private func handleHall(_ request: ScreenFirmwareUpdateControlRequest) async -> ScreenFirmwareUpdateControlResponse {
        do {
            guard let hallCoordinator, request.target == nil, request.path == nil,
                  request.assetsPath == nil, request.manifestPath == nil else {
                throw WirelessHallCalibrationError.unsupported
            }
            guard request.hallValue == nil || [.hallStart, .hallRange, .hallStream, .hallLED, .hallCapture].contains(request.command),
                  request.hallCondition == nil || request.command == .hallLabel else {
                throw DeviceFirmwareUpdateError.invalidRequest("hallValue/hallCondition is not allowed for this command.")
            }
            switch request.command {
            case .hallQuery: try await hallCoordinator.query()
            case .hallStart:
                if let value = request.hallValue {
                    guard (0...3290).contains(value) else { throw DeviceFirmwareUpdateError.invalidRequest("hall start range must be 0...3290 mV.") }
                    try await hallCoordinator.configure(.startRange(UInt16(value)))
                } else { try await hallCoordinator.calibrate() }
            case .hallRange:
                guard let value = request.hallValue, (1...3290).contains(value) else { throw DeviceFirmwareUpdateError.invalidRequest("hall range requires hallValue in 1...3290 mV.") }
                try await hallCoordinator.configure(.setRange(UInt16(value)))
            case .hallStream, .hallLED:
                guard let value = request.hallValue, (0...1).contains(value) else { throw DeviceFirmwareUpdateError.invalidRequest("hall stream/led requires hallValue 0 or 1.") }
                try await hallCoordinator.configure(request.command == .hallStream ? .stream(value == 1) : .led(value == 1))
            case .hallCapture:
                if let seconds = request.hallValue {
                    let limit = WirelessHallCapture.Limits.maxDurationSeconds
                    guard (1...limit).contains(seconds) else { throw DeviceFirmwareUpdateError.invalidRequest("hall capture accepts 1...\(limit) seconds.") }
                }
                try await hallCoordinator.startCapture(seconds: request.hallValue ?? WirelessHallCapture.Limits.maxDurationSeconds)
            case .hallCaptureStop: await hallCoordinator.stopCapture()
            case .hallLabel:
                guard let condition = request.hallCondition else { throw DeviceFirmwareUpdateError.invalidRequest("hall label requires hallCondition.") }
                try await hallCoordinator.markCondition(condition)
            case .hallCancel: try await hallCoordinator.cancel()
            default: break
            }
            let snapshot = await hallCoordinator.snapshot()
            let completed = request.command != .hallStart || snapshot.phase == .succeeded
            let failure = snapshot.failure.map { ScreenFirmwareUpdateControlError(code: "hall_failed", message: String(describing: $0)) }
            return .init(id: request.id, ok: snapshot.failure == nil && completed, snapshot: nil,
                         error: failure ?? (completed ? nil : .init(code: "hall_not_completed", message: "Calibration did not complete.")),
                         hallSnapshot: snapshot)
        } catch let error as DeviceFirmwareUpdateError {
            return .init(id: request.id, ok: false, snapshot: nil,
                         error: .init(code: "hall_invalid_request", message: error.localizedDescription),
                         hallSnapshot: await hallCoordinator?.snapshot())
        } catch {
            return .init(id: request.id, ok: false, snapshot: nil,
                         error: .init(code: "hall_failed", message: String(describing: error)),
                         hallSnapshot: await hallCoordinator?.snapshot())
        }
    }

    private func handleWorkflow(_ request: ScreenFirmwareUpdateControlRequest) async -> ScreenFirmwareUpdateControlResponse {
        do {
            guard let workflowCoordinator, request.target == nil, request.path == nil,
                  request.assetsPath == nil, request.manifestPath == nil else {
                throw DeviceFirmwareUpdateError.invalidRequest("Workflow commands use only the bundled update plan.")
            }
            switch request.command {
            case .update: try await workflowCoordinator.startBundledUpdate()
            case .cancelWaiting: await workflowCoordinator.cancelWaiting()
            case .workflowReconcile: try await workflowCoordinator.reconcile()
            case .resetFailed: try await workflowCoordinator.resetFailedUpdate()
            default: await workflowCoordinator.refresh()
            }
            return .init(id: request.id, ok: true, snapshot: nil, workflowSnapshot: await workflowCoordinator.snapshot())
        } catch {
            return .init(id: request.id, ok: false, snapshot: nil,
                error: .init(code: Self.errorCode(for: error), message: error.localizedDescription),
                workflowSnapshot: await workflowCoordinator?.snapshot())
        }
    }

    private func handleDevice(_ request: ScreenFirmwareUpdateControlRequest) async -> ScreenFirmwareUpdateControlResponse {
        guard let deviceCoordinator, let target = request.target else {
            return .init(id: request.id, ok: false, snapshot: nil,
                error: .init(code: "unavailable", message: "Device firmware service is unavailable."))
        }
        do {
            guard request.command != .restart, request.command != .txusb else {
                throw DeviceFirmwareUpdateError.invalidRequest("Unsupported command/options for the selected target.")
            }
            let result: DeviceFirmwareUpdateSnapshot
            switch request.command {
            case .status, .inspect, .reconcile:
                guard request.path == nil, request.assetsPath == nil, request.manifestPath == nil else {
                    throw DeviceFirmwareUpdateError.invalidRequest("This command does not accept image paths.")
                }
                switch request.command {
                case .status: result = try await deviceCoordinator.status(target: target)
                case .inspect: result = try await deviceCoordinator.inspect(target: target)
                default: result = try await deviceCoordinator.reconcile(target: target)
                }
            case .preflight, .install:
                if request.path == nil {
                    guard request.manifestPath == nil, request.assetsPath == nil else {
                        throw DeviceFirmwareUpdateError.invalidRequest("Bundled firmware does not accept external manifest/assets overrides.")
                    }
                    if request.command == .preflight {
                        result = .init(target: target, image: try await deviceCoordinator.preflight(target: target))
                    } else {
                        result = try await deviceCoordinator.install(target: target)
                    }
                    break
                }
                guard let path = request.path, path.hasPrefix("/"),
                      request.manifestPath.map({ $0.hasPrefix("/") }) ?? true,
                      request.assetsPath.map({ $0.hasPrefix("/") }) ?? true else {
                    throw DeviceFirmwareUpdateError.invalidRequest("Absolute image / manifest / assets paths required.")
                }
                let manifest = request.manifestPath.map { URL(fileURLWithPath: $0) }
                let assets = request.assetsPath.map { URL(fileURLWithPath: $0) }
                if request.command == .preflight {
                    let metadata = try await deviceCoordinator.preflight(target: target,
                        imageURL: URL(fileURLWithPath: path), manifestURL: manifest, assetsURL: assets)
                    result = .init(target: target, image: metadata)
                } else {
                    result = try await deviceCoordinator.install(target: target,
                        imageURL: URL(fileURLWithPath: path), manifestURL: manifest, assetsURL: assets)
                }
            case .hallQuery, .hallStart, .hallCancel, .hallStatus, .hallRange, .hallStream, .hallLED, .hallCapture, .hallCaptureStop, .hallLabel, .restart, .txusb, .update, .workflowStatus, .cancelWaiting, .workflowReconcile, .resetFailed:
                throw DeviceFirmwareUpdateError.invalidRequest("Use the existing P4 command without --target.")
            }
            return .init(id: request.id, ok: true, snapshot: nil, deviceSnapshot: result)
        } catch {
            return .init(id: request.id, ok: false, snapshot: nil,
                error: .init(code: Self.errorCode(for: error), message: error.localizedDescription),
                deviceSnapshot: await deviceCoordinator.snapshot())
        }
    }

    private func inspectImage(
        for request: ScreenFirmwareUpdateControlRequest
    ) throws -> ScreenFirmwareImageArtifact {
        guard let path = request.path,
              path.hasPrefix("/") else {
            throw ScreenFirmwareUpdateControlHandlerError.pathRequired(request.command)
        }
        return try imageInspector.inspectImage(at: URL(fileURLWithPath: path))
    }

    private func requireImageSelectionAvailable() async throws {
        let snapshot = await coordinator.refreshActivationStatus()
        guard snapshot.allowsImageSelection else {
            throw ScreenFirmwareUpdateControlHandlerError.imageSelectionBlocked
        }
    }

    private func inspectAssets(for request: ScreenFirmwareUpdateControlRequest,
                               image: ScreenFirmwareImageArtifact) throws -> ScreenUIAssetArtifact? {
        guard let path = request.assetsPath else { return nil }
        guard path.hasPrefix("/"), let assetsInspector,
              image.metadata.projectName == "lvgl_demo_v9", image.metadata.byteCount <= 0x300000,
              image.metadata.elfSHA256?.count == 64 else {
            throw ScreenUIAssetError.invalidArtifact("bundle requires a Screen App and an absolute resource path")
        }
        return try assetsInspector.inspectAssets(at: URL(fileURLWithPath: path))
    }

    private func rejectPath(
        in request: ScreenFirmwareUpdateControlRequest
    ) throws {
        guard request.path == nil, request.assetsPath == nil else {
            throw ScreenFirmwareUpdateControlHandlerError.pathNotAllowed(request.command)
        }
    }

    private func success(
        id: UUID,
        snapshot: ScreenFirmwareUpdateSnapshot,
        image: ScreenFirmwareImageMetadata? = nil,
        activation: ScreenFirmwareActivationRecord? = nil,
        confirmation: ScreenFirmwareActivationConfirmation? = nil,
        inspection: ScreenFirmwareDeviceInspection? = nil,
        resources: ScreenUIAssetMetadata? = nil
    ) -> ScreenFirmwareUpdateControlResponse {
        ScreenFirmwareUpdateControlResponse(
            id: id,
            ok: true,
            snapshot: snapshot,
            image: image,
            activation: activation,
            confirmation: confirmation,
            inspection: inspection,
            resources: resources
        )
    }

    private static func errorCode(for error: any Error) -> String {
        switch error {
        case is ControllerUSBCheckError: "controller_usb_unavailable"
        case is DeviceFirmwareDisplayError: "ota_display_unavailable"
        case is MicFirmwareImageError: "image_preflight_failed"
        case is MicFirmwareTransportError: "device_transport_failed"
        case is MicFirmwareJournalError: "activation_journal_failed"
        case is DeviceFirmwareUpdateError: "device_update_failed"
        case is ScreenFirmwareUpdateControlHandlerError:
            "invalid_request"
        case is ScreenFirmwareImagePreflightError:
            "image_preflight_failed"
        case is ScreenUIAssetError:
            "resources_failed"
        case is ScreenFirmwareUpdateError:
            "install_failed"
        case is ScreenFirmwareActivationError:
            "activation_failed"
        case is ScreenFirmwareDeviceInspectionError:
            "inspection_failed"
        case is ScreenFirmwareDeviceRestartError:
            "restart_failed"
        default:
            "internal_error"
        }
    }
}
