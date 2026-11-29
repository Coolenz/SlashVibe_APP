import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

protocol DeviceInitializationCoordination: Sendable {
    func makeSnapshotStream() async -> AsyncStream<DeviceInitializationSnapshot>
    func snapshot() async -> DeviceInitializationSnapshot
    func checkDevice() async throws
    func initialize(hallRange: DeviceHallRange) async throws
}
extension DeviceInitializationCoordinator: DeviceInitializationCoordination {}

struct DeviceInitializationUIState: Equatable {
    var snapshot = DeviceInitializationSnapshot()
    var isHydrated = false
    var actionInFlight = false
    var actionError: DeviceInitializationError?
    var hallRangeInput = "15"
    var hallRange: DeviceHallRange? { try? DeviceHallRange(input: hallRangeInput) }
    var hallRangeError: DeviceInitializationError? {
        guard let hallRange else { return .invalidHallRange }
        if hallRange != .default, let capabilities = snapshot.capabilities, !capabilities.supportsCustomHallRange {
            return .unsupportedHallRange
        }
        return nil
    }
    var isWorking: Bool { actionInFlight || snapshot.isWorking }

    var canStart: Bool {
        isHydrated && !isWorking && snapshot.capabilities?.supportsCombinedInitialization == true && hallRangeError == nil
    }
}

@MainActor
final class DeviceInitializationModel: ObservableObject {
    @Published private(set) var uiState = DeviceInitializationUIState()
    private let coordinator: any DeviceInitializationCoordination

    init(coordinator: any DeviceInitializationCoordination) { self.coordinator = coordinator }

    func observe() async {
        let stream = await coordinator.makeSnapshotStream()
        for await snapshot in stream {
            guard !Task.isCancelled else { return }
            var value = uiState; value.snapshot = snapshot; value.isHydrated = true
            uiState = value
        }
    }

    func setHallRangeInput(_ input: String) {
        guard !uiState.isWorking else { return }
        var value = uiState; value.hallRangeInput = input; uiState = value
    }

    func perform(checkOnly: Bool) {
        // This task survives dismissal of the sheet; only observation is view-scoped.
        Task { await Task.yield(); await execute(checkOnly: checkOnly) }
    }

    func execute(checkOnly: Bool) async {
        guard uiState.isHydrated, !uiState.isWorking else { return }
        if !checkOnly, !uiState.canStart { return }
        var value = uiState; value.actionInFlight = true; value.actionError = nil; uiState = value
        do {
            if checkOnly { try await coordinator.checkDevice() }
            else {
                let hallRange = try DeviceHallRange(input: uiState.hallRangeInput)
                try await coordinator.initialize(hallRange: hallRange)
            }
        } catch {
            value = uiState
            value.actionError = error as? DeviceInitializationError ?? .transport(error.localizedDescription)
            uiState = value
        }
        value = uiState; value.snapshot = await coordinator.snapshot(); value.actionInFlight = false
        uiState = value
    }

    static func errorText(_ error: DeviceInitializationError) -> String {
        switch error {
        case .busy: L10n.AppDevice.initializationBusy
        case .notConnected, .disconnected: L10n.AppDevice.initializationDisconnected
        case .unresolvedActivation: L10n.AppDevice.initializationActivationBlocked
        case .unsupportedDevice: L10n.AppDevice.initializationUnsupportedDevice
        case .unsupportedFirmware: L10n.AppDevice.initializationUnsupportedFirmware
        case .invalidHallRange: L10n.AppDevice.initializationInvalidHallRange
        case .unsupportedHallRange: L10n.AppDevice.initializationUnsupportedHallRange
        case .invalidResponse: L10n.AppDevice.initializationInvalidResponse
        case .timeout: L10n.AppDevice.initializationResponseTimeout
        case .cancelled: L10n.AppDevice.initializationCancelled
        case .rejected: L10n.AppDevice.initializationRejected
        case .deviceFailed: L10n.AppDevice.initializationDeviceFailed
        case .transport: L10n.AppDevice.initializationTransportFailed
        }
    }

}
