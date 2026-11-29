import AppKit
import CoreGraphics
import OSLog
import SlashVibeDomain
import SlashVibeDeviceProtocols

public enum HostDisplayPowerMonitorError: Error, Equatable, Sendable {
    case displayQueryFailed(Int32)
    case noOnlineDisplays
}

@MainActor
public final class HostDisplayPowerMonitor {
    public private(set) var state: HostDisplayPowerState?

    private struct Observation: @unchecked Sendable {
        let center: NotificationCenter
        let token: any NSObjectProtocol
    }

    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "displayPower")
    private let workspaceNotifications: NotificationCenter
    private let applicationNotifications: NotificationCenter
    private let readState: @MainActor () throws -> HostDisplayPowerState
    private let readDisplayIDs: @MainActor () throws -> Set<CGDirectDisplayID>?
    private let reconciliationInterval: Duration
    private let reconciliationSamples: Int
    private let onChange: @MainActor (HostDisplayPowerState) -> Void
    private var observations: [Observation] = []
    private var workspacePowerState: HostDisplayPowerState?
    private var displayIDs: Set<CGDirectDisplayID>?
    private var topologyReconciliation: Task<Void, Never>?
    private var reconciliationID: UUID?

    public convenience init(onChange: @escaping @MainActor (HostDisplayPowerState) -> Void) {
        self.init(
            workspaceNotifications: NSWorkspace.shared.notificationCenter,
            applicationNotifications: .default,
            readState: Self.readSystemState,
            readDisplayIDs: { try Self.readOnlineDisplayIDs() },
            onChange: onChange
        )
    }

    init(
        workspaceNotifications: NotificationCenter,
        applicationNotifications: NotificationCenter,
        readState: @escaping @MainActor () throws -> HostDisplayPowerState,
        readDisplayIDs: @escaping @MainActor () throws -> Set<CGDirectDisplayID>? = { nil },
        reconciliationInterval: Duration = .milliseconds(250),
        reconciliationSamples: Int = 12,
        onChange: @escaping @MainActor (HostDisplayPowerState) -> Void
    ) {
        self.workspaceNotifications = workspaceNotifications
        self.applicationNotifications = applicationNotifications
        self.readState = readState
        self.readDisplayIDs = readDisplayIDs
        self.reconciliationInterval = reconciliationInterval
        self.reconciliationSamples = reconciliationSamples
        self.onChange = onChange
    }

    public func start() {
        guard observations.isEmpty else { return }
        workspacePowerState = nil
        displayIDs = try? readDisplayIDs()
        observe(NSWorkspace.screensDidSleepNotification, center: workspaceNotifications, powerState: .asleep)
        observe(NSWorkspace.screensDidWakeNotification, center: workspaceNotifications, powerState: .awake)
        observe(NSApplication.didChangeScreenParametersNotification, center: applicationNotifications)
        refresh(source: "start")
    }

    public func stop() {
        for observation in observations { observation.center.removeObserver(observation.token) }
        observations.removeAll()
        cancelReconciliation()
        workspacePowerState = nil
        displayIDs = nil
    }

    deinit {
        for observation in observations { observation.center.removeObserver(observation.token) }
    }

    private func observe(_ name: Notification.Name, center: NotificationCenter,
                         powerState: HostDisplayPowerState? = nil) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.observations.isEmpty else { return }
                Self.logger.notice("Host display notification name=\(name.rawValue, privacy: .public)")
                if let powerState {
                    self.handlePowerNotification(powerState, source: name.rawValue)
                } else {
                    self.screenConfigurationChanged(source: name.rawValue)
                }
            }
        }
        observations.append(Observation(center: center, token: token))
    }

    private func cancelReconciliation() {
        topologyReconciliation?.cancel()
        topologyReconciliation = nil
        reconciliationID = nil
    }

    private func handlePowerNotification(_ powerState: HostDisplayPowerState, source: String) {
        cancelReconciliation()
        workspacePowerState = powerState
        do {
            guard let current = try readDisplayIDs() else {
                publish(powerState, source: source)
                return
            }
            let topologyChanged = displayIDs != nil && displayIDs != current
            displayIDs = current
            if powerState == .awake { publish(.awake, source: source) }
            if current.count == 1 && !topologyChanged {
                publish(powerState, source: source)
                scheduleReconciliation(source: source, expectedIDs: current, waitForTopologyChange: true)
            } else {
                scheduleReconciliation(source: source, expectedIDs: current)
            }
        } catch {
            Self.logger.error("Cannot read host display topology: \(String(describing: error), privacy: .public)")
            if powerState == .awake { publish(.awake, source: source) }
            scheduleReconciliation(source: source, expectedIDs: displayIDs)
        }
    }

    private func screenConfigurationChanged(source: String) {
        do {
            guard let current = try readDisplayIDs() else {
                refresh(source: source)
                return
            }
            let previous = displayIDs
            if previous == nil && workspacePowerState == nil { refresh(source: source) }
            if current == previous { refresh(source: source) }
            if topologyReconciliation == nil {
                displayIDs = current
                scheduleReconciliation(source: source, expectedIDs: current,
                    waitForTopologyChange: current == previous && workspacePowerState != nil && current.count == 1)
            }
        } catch {
            Self.logger.error("Cannot read host display topology: \(String(describing: error), privacy: .public)")
            if topologyReconciliation == nil {
                scheduleReconciliation(source: source, expectedIDs: displayIDs,
                    waitForTopologyChange: workspacePowerState != nil && displayIDs?.count == 1)
            }
        }
    }

    private func scheduleReconciliation(source: String, expectedIDs: Set<CGDirectDisplayID>?,
                                        waitForTopologyChange: Bool = false) {
        cancelReconciliation()
        let interval = reconciliationInterval
        let sampleLimit = reconciliationSamples
        let operationID = UUID()
        reconciliationID = operationID
        // Stable samples prevent transient display enumeration from overriding the power event.
        topologyReconciliation = Task { @MainActor [weak self] in
            defer {
                if self?.reconciliationID == operationID {
                    self?.topologyReconciliation = nil
                    self?.reconciliationID = nil
                }
            }
            var ids = expectedIDs
            var changed = !waitForTopologyChange
            var previousSample: HostDisplayPowerState?
            var stableSample: HostDisplayPowerState?
            var sampleCount = 0
            while true {
                let delay = sampleCount < sampleLimit ? interval : interval * 4
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !self.observations.isEmpty, !Task.isCancelled else { return }
                do {
                    guard let before = try self.readDisplayIDs() else { return }
                    if before != ids {
                        ids = before
                        self.displayIDs = before
                        changed = true
                        previousSample = nil
                        stableSample = nil
                        sampleCount = 0
                    }
                    guard changed else {
                        sampleCount = min(sampleCount + 1, sampleLimit)
                        continue
                    }
                    let sampled = try self.readState()
                    guard try self.readDisplayIDs() == before else {
                        previousSample = nil
                        stableSample = nil
                        continue
                    }
                    stableSample = sampled == previousSample ? sampled : nil
                    previousSample = sampled
                    sampleCount = min(sampleCount + 1, sampleLimit)
                    guard sampleCount >= sampleLimit, let stableSample else { continue }
                    self.workspacePowerState = nil
                    self.publish(stableSample, source: source)
                } catch {
                    previousSample = nil
                    stableSample = nil
                    Self.logger.error("Cannot reconcile host display topology: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    private func refresh(source: String) {
        guard !observations.isEmpty else { return }
        do {
            let current = try readState()
            // The dedicated power notification expresses a transition that has already happened; a topology query must not undo it with a stale reading.
            if let workspacePowerState {
                if current != workspacePowerState {
                    Self.logger.notice("Host display query differs source=\(source, privacy: .public) sampled=\(current.rawValue, privacy: .public) workspace=\(workspacePowerState.rawValue, privacy: .public)")
                }
                return
            }
            publish(current, source: source)
        } catch {
            Self.logger.error("Cannot read host display power: \(String(describing: error), privacy: .public)")
        }
    }

    private func publish(_ current: HostDisplayPowerState, source: String) {
        guard current != state else { return }
        state = current
        Self.logger.notice("Host display power state=\(current.rawValue, privacy: .public) source=\(source, privacy: .public)")
        onChange(current)
    }

    static func aggregate(_ sleepingDisplays: [Bool]) throws -> HostDisplayPowerState {
        guard !sleepingDisplays.isEmpty else { throw HostDisplayPowerMonitorError.noOnlineDisplays }
        return sleepingDisplays.allSatisfy { $0 } ? .asleep : .awake
    }

    private static func readOnlineDisplayIDs() throws -> Set<CGDirectDisplayID> {
        var count: UInt32 = 0
        let countResult = CGGetOnlineDisplayList(0, nil, &count)
        guard countResult == .success else {
            throw HostDisplayPowerMonitorError.displayQueryFailed(countResult.rawValue)
        }
        guard count > 0 else { throw HostDisplayPowerMonitorError.noOnlineDisplays }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        let listResult = CGGetOnlineDisplayList(count, &displays, &count)
        guard listResult == .success else {
            throw HostDisplayPowerMonitorError.displayQueryFailed(listResult.rawValue)
        }
        guard count > 0 else { throw HostDisplayPowerMonitorError.noOnlineDisplays }
        return Set(displays.prefix(Int(count)))
    }

    private static func readSystemState() throws -> HostDisplayPowerState {
        let displays = try readOnlineDisplayIDs()
        return try aggregate(displays.map { CGDisplayIsAsleep($0) != 0 })
    }
}
