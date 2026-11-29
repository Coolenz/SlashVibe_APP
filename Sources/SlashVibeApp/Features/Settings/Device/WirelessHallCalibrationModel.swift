import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

protocol WirelessHallCalibrationCoordination: Sendable {
    func makeSnapshotStream() async -> AsyncStream<WirelessHallCalibrationSnapshot>
    func snapshot() async -> WirelessHallCalibrationSnapshot
    func calibrate() async throws
    func query() async throws
    func cancel() async throws
    func configure(_ operation: WirelessHallOperation) async throws
    func startCapture(seconds: Int) async throws
    func stopCapture() async
    func markCondition(_ condition: WirelessHallCondition) async throws
}
extension WirelessHallCalibrationCoordinator: WirelessHallCalibrationCoordination {}

struct WirelessHallCalibrationUIState: Equatable {
    var snapshot = WirelessHallCalibrationSnapshot()
    var isHydrated = false
    var actionInFlight = false
    var cancellationInFlight = false
    var actionError: WirelessHallCalibrationError?
    var canStart: Bool { isHydrated && !actionInFlight && !cancellationInFlight && !snapshot.isWorking }
    var canCancel: Bool {
        snapshot.capture?.active != true && !cancellationInFlight && (snapshot.phase == .running || snapshot.phase == .preparing ||
        (!snapshot.isWorking && !actionInFlight && (snapshot.observation?.isActive == true || snapshot.phase == .outcomeUnknown)))
    }
}

@MainActor
final class WirelessHallCalibrationModel: ObservableObject {
    @Published private(set) var uiState = WirelessHallCalibrationUIState()
    private let coordinator: any WirelessHallCalibrationCoordination
    init(coordinator: any WirelessHallCalibrationCoordination) { self.coordinator = coordinator }

    func capture() { Task { await auxiliary { try await self.coordinator.startCapture(seconds: WirelessHallCapture.Limits.maxDurationSeconds) } } }
    func stopCapture() { Task { await auxiliary { await self.coordinator.stopCapture() } } }
    func mark(_ condition: WirelessHallCondition) { Task { await auxiliary { try await self.coordinator.markCondition(condition) } } }
    private func auxiliary(_ action: () async throws -> Void) async {
        await Task.yield()
        var value = uiState; value.actionError = nil; uiState = value
        do { try await action() }
        catch { var value = uiState; value.actionError = error as? WirelessHallCalibrationError ?? .transport(error.localizedDescription); uiState = value }
    }
    /// JSONL: one WirelessHallCaptureRecord per line, with time in ISO-8601 including milliseconds.
    func exportCaptureData() -> Data? {
        let records = uiState.snapshot.capture?.records ?? []
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.ISO8601Format(.init(includingFractionalSeconds: true)))
        }
        var data = Data()
        for record in records {
            guard let line = try? encoder.encode(record) else { return nil }
            data.append(line); data.append(0x0a)
        }
        return data
    }
    func reportExportFailure(_ error: Error) {
        var value = uiState; value.actionError = .transport(error.localizedDescription); uiState = value
    }
    func observe() async {
        let stream = await coordinator.makeSnapshotStream()
        for await snapshot in stream {
            guard !Task.isCancelled else { return }
            var value = uiState; value.snapshot = snapshot; value.isHydrated = true; uiState = value
        }
    }
    func perform(_ operation: WirelessHallOperation) {
        Task { await Task.yield(); await execute(operation) }
    }
    func execute(_ operation: WirelessHallOperation) async {
        guard operation == .cancel ? uiState.canCancel : uiState.canStart else { return }
        var value = uiState; value.actionError = nil
        if operation == .cancel { value.cancellationInFlight = true }
        else { value.actionInFlight = true }
        uiState = value
        var error: WirelessHallCalibrationError?
        do {
            switch operation {
            case .query: try await coordinator.query()
            case .start: try await coordinator.calibrate()
            case .cancel: try await coordinator.cancel()
            case .startRange, .setRange, .stream, .led: try await coordinator.configure(operation)
            case .sample: throw WirelessHallCalibrationError.invalidResponse
            }
        } catch let failure { error = failure as? WirelessHallCalibrationError ?? .transport(failure.localizedDescription) }
        let snapshot = await coordinator.snapshot()
        value = uiState; value.snapshot = snapshot; value.actionError = error
        if operation == .cancel { value.cancellationInFlight = false }
        else { value.actionInFlight = false }
        uiState = value
    }
    static func errorText(_ error: WirelessHallCalibrationError) -> String {
        switch error {
        case .busy: L10n.AppDevice.initializationBusy
        case .unresolvedActivation: L10n.AppDevice.initializationActivationBlocked
        case .unsupported: L10n.AppDevice.hallUnsupported
        case .invalidResponse: L10n.AppDevice.initializationInvalidResponse
        case .timeout: L10n.AppDevice.hallTimeout
        case .disconnected: L10n.AppDevice.initializationDisconnected
        case .deviceRejected(.busy): L10n.AppDevice.hallCancelBusy
        case .deviceRejected(.noSample): L10n.AppDevice.hallNoSample
        case .deviceRejected(.storage): L10n.AppDevice.hallStorage
        case .deviceRejected(.notEnabled): L10n.AppDevice.hallUnsupported
        case .deviceRejected(.timeout): L10n.AppDevice.hallTimeout
        case .deviceRejected: L10n.AppDevice.initializationDeviceFailed
        case .transport: L10n.AppDevice.initializationTransportFailed
        }
    }
}
