import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct ScreenDebugCoordinatorTests {
    @Test
    func routesInputAndInspectionThroughDedicatedPorts() async {
        let port = ScreenDebugPortDouble()
        let coordinator = makeCoordinator(port: port)

        let input = await coordinator.handle(.init(
            id: UUID(),
            command: .input,
            input: .switchBoardNext
        ))
        let inspection = await coordinator.handle(.init(id: UUID(), command: .inspect))

        #expect(input.ok)
        #expect(await port.inputs == [.switchBoardNext])
        #expect(inspection.ok)
        #expect(inspection.inspection?.device.version == "1.2.3")
    }

    @Test
    func rejectsInvalidPayloadShapesBeforeCallingPorts() async {
        let port = ScreenDebugPortDouble()
        let coordinator = makeCoordinator(port: port)

        let missingInput = await coordinator.handle(.init(id: UUID(), command: .input))
        let inspectWithInput = await coordinator.handle(.init(
            id: UUID(),
            command: .inspect,
            input: .pressPrimary
        ))

        #expect(missingInput.error?.code == "invalid_request")
        #expect(inspectWithInput.error?.code == "invalid_request")
        #expect(await port.inputs.isEmpty)
        #expect(await port.inspectionCount == 0)
    }

    @Test
    func routesShippingAndReadQueriesWithStrictPayloads() async {
        let port = ScreenDebugPortDouble()
        let coordinator = ScreenDebugCoordinator(port: port, shipping: { _ in
            .init(pending: false, confirmed: true, operation: 1, outcome: 3,
                  state: 1, result: 0, guarded: true, generation: 2)
        })
        let version = await coordinator.handle(.init(id: UUID(), command: .version))
        #expect(version.firmwareVersion == "0.3.145")
        let health = await coordinator.handle(.init(id: UUID(), command: .health))
        #expect(health.firmwareHealth?.isValid == false)
        #expect(health.firmwareHealth?.pendingVerify == true)
        let shipping = await coordinator.handle(.init(id: UUID(), command: .shipping, shipping: .arm))
        #expect(shipping.ok)
        #expect(shipping.shipping?.state == 1)
        let invalid = await coordinator.handle(.init(id: UUID(), command: .shipping))
        #expect(invalid.error?.code == "invalid_request")
    }

    @Test
    func reportsPortFailuresWithoutClaimingSuccess() async {
        let port = ScreenDebugPortDouble(failsInput: true)
        let coordinator = makeCoordinator(port: port)

        let response = await coordinator.handle(.init(
            id: UUID(),
            command: .input,
            input: .pressPrimary
        ))

        #expect(!response.ok)
        #expect(response.error?.code == "runtime_suspended")
    }
}

private func makeCoordinator(port: ScreenDebugPortDouble) -> ScreenDebugCoordinator {
    ScreenDebugCoordinator(port: port, shipping: { _ in throw TXShippingError.unsupported })
}

actor ScreenDebugPortDouble: ScreenDebugCommandPort {
    private(set) var inputs: [ScreenInputEventKind] = []
    private(set) var inspectionCount = 0
    private let failsInput: Bool

    init(failsInput: Bool = false) { self.failsInput = failsInput }

    func queryRunningFirmwareHealth() -> ScreenFirmwareHealthSnapshot {
        .init(bindingGeneration: .init(rawValue: 1), state: "pending_verify", pendingVerify: true,
              runningPartition: "ota_1", configuredPartition: "ota_1")
    }

    func queryRunningFirmwareVersion() -> String { "0.3.145" }

    func readTXBattery() throws -> TXBatteryObservation {
        .init(
            battery: USBTXBattery(
                freshness: .fresh, isValid: true, percent: 64,
                isCharging: false, hasExternalPower: false, ageMilliseconds: 250),
            bindingGeneration: .init(rawValue: 1))
    }

    func sendDebugInput(_ input: ScreenInputEventKind) throws {
        if failsInput { throw ScreenDebugCommandError.runtimeSuspended }
        inputs.append(input)
    }

    func inspectScreenDebug() -> ScreenDebugInspection {
        inspectionCount += 1
        return ScreenDebugInspection(
            device: ScreenFirmwareDeviceObservation(
                bindingGeneration: .init(rawValue: 1),
                applicationName: "screen",
                version: "1.2.3",
                runningPartition: "ota_0",
                configuredPartition: "ota_0",
                health: nil
            ),
            mic: nil,
            input: nil
        )
    }
}
