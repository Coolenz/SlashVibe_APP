import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

struct CDCFirmwareInspectionRegistration {
    let binding: CDCSessionBinding
    let box: ScreenFirmwareDeviceInspectionMailbox
}

struct CDCFirmwareRestartRegistration {
    let binding: CDCSessionBinding
    let box: ScreenFirmwareDeviceRestartMailbox
}

final class CDCInspectionHandler: @unchecked Sendable {
    private let lock = NSLock()
    private var inspection: CDCFirmwareInspectionRegistration?
    private var restart: CDCFirmwareRestartRegistration?

    func beginInspection(
        binding: CDCSessionBinding,
        expectsTextEvidence: Bool
    ) throws -> CDCFirmwareInspectionRegistration {
        try lock.withLock {
            guard inspection == nil, restart == nil else {
                throw ScreenFirmwareDeviceInspectionError.inspectionAlreadyInProgress
            }
            let registration = CDCFirmwareInspectionRegistration(
                binding: binding,
                box: ScreenFirmwareDeviceInspectionMailbox(
                    bindingGeneration: EndpointBindingGeneration(rawValue: binding.generation),
                    expectsTextEvidence: expectsTextEvidence
                )
            )
            inspection = registration
            return registration
        }
    }

    func beginRestart(
        binding: CDCSessionBinding
    ) throws -> CDCFirmwareRestartRegistration {
        try lock.withLock {
            guard inspection == nil, restart == nil else {
                throw ScreenFirmwareDeviceRestartError.operationAlreadyInProgress
            }
            let registration = CDCFirmwareRestartRegistration(
                binding: binding,
                box: ScreenFirmwareDeviceRestartMailbox()
            )
            restart = registration
            return registration
        }
    }

    func finishInspection(_ box: ScreenFirmwareDeviceInspectionMailbox) {
        lock.withLock {
            if inspection?.box === box { inspection = nil }
        }
    }

    func finishRestart(_ box: ScreenFirmwareDeviceRestartMailbox) {
        lock.withLock {
            if restart?.box === box { restart = nil }
        }
    }

    func inspectionBox(matching binding: CDCSessionBinding) -> ScreenFirmwareDeviceInspectionMailbox? {
        lock.withLock {
            guard inspection?.binding == binding else { return nil }
            return inspection?.box
        }
    }

    func restartBox(matching binding: CDCSessionBinding) -> ScreenFirmwareDeviceRestartMailbox? {
        lock.withLock {
            guard restart?.binding == binding else { return nil }
            return restart?.box
        }
    }

    func invalidate() -> (
        inspection: ScreenFirmwareDeviceInspectionMailbox?,
        restart: ScreenFirmwareDeviceRestartMailbox?
    ) {
        lock.withLock {
            let pending = (inspection?.box, restart?.box)
            inspection = nil
            restart = nil
            return pending
        }
    }
}
