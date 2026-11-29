import Foundation

enum DeviceFirmwareWorkflowPhase: String, Codable, Sendable, Equatable {
    case idle, preparing, waitingForController, installing, succeeded, failed, outcomeUnknown
}

struct DeviceFirmwareWorkflowSnapshot: Codable, Sendable, Equatable {
    var operationID: UUID?
    var plannedTargets: [DeviceFirmwareTarget] = []
    var currentTarget: DeviceFirmwareTarget?
    var completedTargets: [DeviceFirmwareTarget] = []
    var alreadyCurrentTargets: [DeviceFirmwareTarget] = []
    var unavailableTargets: [DeviceFirmwareTarget] = []
    var phase: DeviceFirmwareWorkflowPhase = .idle
    var currentUpdate: DeviceFirmwareUpdateSnapshot?
    var failure: ScreenFirmwareUpdateFailure?

    init() {}
    var isWorking: Bool {
        phase == .preparing || phase == .waitingForController || phase == .installing
    }
}
