import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor DeviceFirmwareWorkflowCoordinator {
    private let device: any DeviceFirmwareWorkflowPort
    private let screen: ScreenFirmwareUpdateCoordinator
    private let controller: any ControllerUSBSource
    private let display: any DeviceFirmwareWorkflowPresentationPort
    private let availableTargets: @Sendable () throws -> [DeviceFirmwareTarget]
    private let controllerSettleTimeout: Duration
    private let controllerPollInterval: Duration
    private var task: Task<Void, Never>?
    private var current = DeviceFirmwareWorkflowSnapshot()
    private var subscribers: [UUID: AsyncStream<DeviceFirmwareWorkflowSnapshot>.Continuation] = [:]

    /// controllerSettleTimeout: P4's USB Host starts lazily, and controller enumeration begins only at the first STATUS;
    /// this is the hardware time for enumeration to stabilize, not waiting for the user to plug in a device — on timeout the target is skipped as "not connected".
    public init(device: any DeviceFirmwareWorkflowPort, screen: ScreenFirmwareUpdateCoordinator,
                controller: any ControllerUSBSource, display: any DeviceFirmwareWorkflowPresentationPort,
                availableTargets: @escaping @Sendable () throws -> [DeviceFirmwareTarget],
                controllerSettleTimeout: Duration = .seconds(5),
                controllerPollInterval: Duration = .seconds(1)) {
        self.device = device; self.screen = screen; self.controller = controller
        self.display = display; self.availableTargets = availableTargets
        self.controllerSettleTimeout = controllerSettleTimeout
        self.controllerPollInterval = controllerPollInterval
    }

    public func snapshot() -> DeviceFirmwareWorkflowSnapshot { current }

    public func makeSnapshotStream() -> AsyncStream<DeviceFirmwareWorkflowSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    public func refresh() async {
        guard task == nil else { return }
        do {
            let targets = try availableTargets()
            let pending = try await device.status(target: .p4)
            guard task == nil else { return }
            var value = current
            value.plannedTargets = [.tx, .rx, .p4].filter { targets.contains($0) }
            if pending.failure?.requiresReconciliation == true {
                value.phase = .outcomeUnknown; value.currentTarget = pending.target
                value.currentUpdate = pending; value.failure = pending.failure
            } else if value.phase == .outcomeUnknown {
                value.phase = .idle; value.failure = nil
            }
            commit(value)
        } catch { fail(error, update: nil) }
    }

    public func startBundledUpdate() throws {
        try startBundledUpdate(downloadedBytes: [:])
    }

    /// downloadedBytes: the bytes of the target package already on disk from the remote distribution flow (the live-read value for the first half of unified progress).
    public func startBundledUpdate(downloadedBytes: [DeviceFirmwareTarget: Int64]) throws {
        guard task == nil else { throw DeviceFirmwareUpdateError.busy }
        var value = DeviceFirmwareWorkflowSnapshot()
        value.operationID = UUID(); value.phase = .preparing; value.plannedTargets = current.plannedTargets
        value.downloadedBytesByTarget = downloadedBytes.isEmpty ? nil : downloadedBytes
        commit(value)
        task = Task { await run() }
    }

    public func cancelWaiting() {
        guard current.phase == .waitingForController else { return }
        task?.cancel()
    }

    public func resetFailedUpdate() async throws {
        guard task == nil else { throw DeviceFirmwareUpdateError.busy }
        var preparing = current; preparing.phase = .preparing; commit(preparing)
        let resetTask = Task {
            defer { task = nil }
            do {
                try await device.resetFailedUpdate()
                var ready = DeviceFirmwareWorkflowSnapshot()
                ready.plannedTargets = current.plannedTargets
                commit(ready)
            } catch { fail(error, update: await device.snapshot()) }
        }
        task = resetTask
        await resetTask.value
    }

    public func reconcile() throws {
        guard task == nil, current.phase == .outcomeUnknown, let target = current.currentTarget else {
            throw DeviceFirmwareUpdateError.invalidRequest("No pending installation to reconcile.")
        }
        var value = current; value.phase = .preparing; commit(value)
        task = Task {
            defer { task = nil }
            do {
                // The result reconciliation of the P4 application does not depend on TX USB/POGO READY;
                // the original coordinator still checks the journal, version and boot health, and TX keeps the presence check.
                if target == .tx { try await waitForController() }
                let result = try await device.reconcile(target: target)
                var value = current; value.currentUpdate = result; value.failure = nil; value.phase = .preparing
                value.completedTargets = []; value.alreadyCurrentTargets = []; value.unavailableTargets = []
                commit(value)
                await run()
            } catch { fail(error, update: await device.snapshot()) }
        }
    }

    private func run() async {
        defer { task = nil }
        var progressTask: Task<Void, Never>?
        defer { progressTask?.cancel() }
        do {
            let targets = try availableTargets()
            var value = current
            value.plannedTargets = [.tx, .rx, .p4].filter { targets.contains($0) }
            commit(value)
            // A new release may carry no images (or omit the pending target).
            // Package selection must never hide a durable activation outcome.
            let pending = try await device.status(target: .p4)
            guard pending.failure?.requiresReconciliation != true else {
                var blocked = current; blocked.currentTarget = pending.target; commit(blocked)
                throw DeviceFirmwareUpdateError.unresolvedActivation
            }
            guard !value.plannedTargets.isEmpty else {
                value.phase = .idle; commit(value); return
            }
            var images: [DeviceFirmwareImageMetadata] = []
            for target in value.plannedTargets { images.append(try await device.preflight(target: target)) }
            var weightsValue = current
            weightsValue.packageByteWeights = Self.packageWeights(for: images)
            commit(weightsValue)
            let stream = await device.makeSnapshotStream()
            progressTask = Task { [weak self] in
                for await update in stream {
                    guard !Task.isCancelled else { break }
                    await self?.receive(update)
                }
            }
            let plan = images
            try await screen.withFirmwareWorkflow { [self] owner in
                try await execute(plan, owner: owner)
                try await display.presentFirmwareWorkflow(.init(phase: .succeeded, total: plan.count))
            }
            value = current; value.phase = .succeeded; value.currentTarget = nil; value.failure = nil
            commit(value)
        } catch is CancellationError {
            var value = current; value.phase = .idle; value.currentTarget = nil; value.currentUpdate = nil; value.failure = nil
            let display = self.display
            do { try await Task { try await display.presentFirmwareWorkflow(.init(phase: .hidden)) }.value; commit(value) }
            catch { fail(error, update: nil) }
        } catch {
            fail(error, update: await device.snapshot())
            if error as? DeviceFirmwareDisplayError == .unsupported { return }
            // An undecided handoff (outcomeUnknown) does not light a failure page on the device screen: an undecided conclusion keeps the normal UI,
            // and the wait is presented and automatically reconciled on the App side.
            let displayPhase: DeviceFirmwareDisplayPhase = current.phase == .failed ? .failed : .hidden
            // Display failure cannot erase the original installation error or journal.
            do { try await display.presentFirmwareWorkflow(.init(phase: displayPhase, total: current.plannedTargets.count)) }
            catch {
                var value = current
                let original = value.failure?.description ?? "OTA failed"
                value.failure = .init(description: original + "\n" + error.localizedDescription,
                    requiresReconciliation: value.phase == .outcomeUnknown,
                    diagnostic: String(reflecting: error))
                commit(value)
            }
        }
    }

    /// Per target: connection snapshot → version verdict → install. TX/RX that are not connected or unreadable are skipped per target without waiting for assembly;
    /// P4 being unreadable is the CDC root cause (TX/RX both bridge through it), and the whole batch fails explicitly.
    private func execute(_ images: [DeviceFirmwareImageMetadata], owner: UUID) async throws {
        var remaining = images
        // An old receiver can update itself with the existing P4 OTA page. Bootstrap
        // it within this click, then use the negotiated unified page for peripherals.
        do {
            try await display.presentFirmwareWorkflow(.init(phase: .hidden, total: images.count))
        } catch DeviceFirmwareDisplayError.unsupported {
            guard let p4 = images.first(where: { $0.target == .p4 }) else { throw DeviceFirmwareDisplayError.unsupported }
            var value = current
            value.plannedTargets = [.p4] + images.filter { $0.target != .p4 }.map(\.target)
            value.currentTarget = .p4
            commit(value)
            let before = try await device.inspect(target: .p4, workflowID: owner)
            guard try DeviceFirmwareVersionPolicy.decision(image: p4, observation: before) == .install else {
                throw DeviceFirmwareUpdateError.invalidRequest("The receiver requires newer P4 firmware; same-version packages cannot bootstrap it.")
            }
            try Task.checkCancellation()
            value = current; value.phase = .installing; commit(value)
            _ = try await device.install(target: p4.target, workflowID: owner)
            value = current; value.completedTargets.append(.p4); commit(value)
            remaining = images.filter { $0.target != .p4 }
            // A package that still cannot advertise the UI capability must fail explicitly.
            try await display.presentFirmwareWorkflow(.init(
                phase: remaining.isEmpty ? .hidden : .waitingForController, total: images.count))
        }
        for image in remaining {
            let ordinal = (current.plannedTargets.firstIndex(of: image.target) ?? 0) + 1
            var value = current; value.currentTarget = image.target; value.currentUpdate = nil
            commit(value)
            // TX presence is reported directly by P4's USB Host; RX has no independent presence signal and is decided by the inspect round trip below.
            if image.target == .tx {
                do { try await waitForController() }
                catch ControllerUSBCheckError.timeout {
                    markUnavailable(.tx)
                    continue
                }
            }
            let decision: DeviceFirmwareInstallDecision
            do {
                let before = try await device.inspect(target: image.target, workflowID: owner)
                decision = try DeviceFirmwareVersionPolicy.decision(image: image, observation: before)
            } catch let error as CancellationError { throw error }
            catch let error as DeviceFirmwareUpdateError where error == .busy || error == .unresolvedActivation {
                throw error
            } catch {
                if image.target == .p4 { throw error }
                markUnavailable(image.target)
                continue
            }
            if decision == .alreadyCurrent {
                value = current; value.alreadyCurrentTargets.append(image.target); commit(value)
                continue
            }
            try await display.presentFirmwareWorkflow(.init(phase: .transferring, target: image.target, ordinal: ordinal, total: images.count))
            try Task.checkCancellation()
            value = current; value.phase = .installing; commit(value)
            _ = try await device.install(target: image.target, workflowID: owner)
            value = current; value.completedTargets.append(image.target); commit(value)
        }
        // The page allows tapping update only when there is a connected owing target; reaching here with no target reachable is an anomaly of the device
        // dropping between the check and the install, and the whole batch not being updated must not be masked as "success".
        if current.completedTargets.isEmpty, current.alreadyCurrentTargets.isEmpty,
           !current.unavailableTargets.isEmpty {
            throw DeviceFirmwareUpdateError.invalidRequest(
                "No planned firmware target could be reached or read; nothing was updated.")
        }
    }

    private func markUnavailable(_ target: DeviceFirmwareTarget) {
        var value = current
        value.unavailableTargets.append(target)
        value.currentTarget = nil
        commit(value)
    }

    /// Wait for P4's USB Host to enumerate the controller and complete the protocol handshake; beyond the settle time it is treated as not connected.
    private func waitForController() async throws {
        var value = current; value.phase = .waitingForController; commit(value)
        let deadline = ContinuousClock.now.advanced(by: controllerSettleTimeout)
        while true {
            try Task.checkCancellation()
            do {
                try await display.presentFirmwareWorkflow(.init(phase: .waitingForController, total: current.plannedTargets.count))
                if try await controller.checkControllerUSB().isReady { return }
            } catch ControllerUSBCheckError.timeout {
            } catch ControllerUSBCheckError.unavailable {
            } catch DeviceFirmwareDisplayError.transport {
            }
            guard ContinuousClock.now < deadline else { throw ControllerUSBCheckError.timeout }
            try await Task.sleep(for: controllerPollInterval)
        }
    }

    /// Composition of the unified progress denominator: target → image + assets byte counts (live-read from preflight metadata).
    private static func packageWeights(for images: [DeviceFirmwareImageMetadata]) -> [DeviceFirmwareTarget: Int64]? {
        guard !images.isEmpty else { return nil }
        var weights: [DeviceFirmwareTarget: Int64] = [:]
        for image in images {
            weights[image.target] = Int64(image.byteCount) + Int64(image.assetsByteCount ?? 0)
        }
        return weights
    }

    private func receive(_ update: DeviceFirmwareUpdateSnapshot) {
        guard task != nil, current.phase == .installing, current.currentTarget == update.target else { return }
        var value = current; value.currentUpdate = update; commit(value)
    }

    private func fail(_ error: any Error, update: DeviceFirmwareUpdateSnapshot?) {
        var value = current
        let unresolved = update?.failure?.requiresReconciliation == true || error as? DeviceFirmwareUpdateError == .unresolvedActivation
        value.phase = unresolved ? .outcomeUnknown : .failed
        value.currentUpdate = update
        if unresolved { value.currentTarget = update?.target ?? value.currentTarget }
        value.failure = .init(description: error.localizedDescription, requiresReconciliation: unresolved,
                             diagnostic: String(reflecting: error))
        commit(value)
    }
    private func commit(_ value: DeviceFirmwareWorkflowSnapshot) {
        guard current != value else { return }
        current = value
        for subscriber in subscribers.values { subscriber.yield(value) }
    }
    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }
}
