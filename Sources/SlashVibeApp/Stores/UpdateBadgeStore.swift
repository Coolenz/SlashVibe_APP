import Combine
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Update badge store: merges the software update phase, the firmware verdict, and the workflow working state, using
/// UpdateBadgeArbitration to arbitrate a single badge owner; it also exposes the firmware verdict summary
/// to the Settings page's device section. The subscription stream is established by attach and lives with the process.
/// This store is forwarded globally through AppServices: it publishes only display semantics (phase / version / badge owner /
/// reminder candidate); download and staging byte progress is not persisted — a progress tick must not trigger a whole-shell re-render.
@MainActor
final class UpdateBadgeStore: ObservableObject {
    /// Display state of the Settings software update summary row (phase / updatable version / failed and retryable).
    struct SoftwareUpdateSummary: Equatable {
        var phase: SoftwareUpdatePhase = .idle
        var availableVersionText: String = ""
        /// nil = no failure. Failure details are shown inside the update dialog; the summary row only distinguishes whether retry is possible.
        var failureIsRetryable: Bool? = nil
    }

    /// Display content of the reminder bubble: UpdateNoticePolicy candidate + app update highlights (taken per the UI language).
    /// The "pop up once per version" dismissal memory belongs to the view-layer preferences; the store only supplies the candidate.
    struct UpdateNotice: Equatable {
        var kind: UpdateBadgeKind
        var identity: String
        var versionText: String
        var noteTextZh: String
        var noteTextEn: String

        init(from candidate: UpdateBadgeNotice, noteTextZh: String, noteTextEn: String) {
            self.kind = candidate.kind
            self.identity = candidate.identity
            self.versionText = candidate.versionText
            self.noteTextZh = noteTextZh
            self.noteTextEn = noteTextEn
        }
    }

    @Published private(set) var badge: UpdateBadgeKind?
    @Published private(set) var notice: UpdateNotice?
    @Published private(set) var firmwarePlanStatus: DeviceFirmwareRemotePlanStatus = .notChecked
    @Published private(set) var softwareSummary = SoftwareUpdateSummary()

    private var servicesActive = false
    private var workflowWorking = false
    private var availableNotesZh = ""
    private var availableNotesEn = ""
    private var observationTasks: [Task<Void, Never>] = []

    func setServicesActive(_ active: Bool) {
        guard servicesActive != active else { return }
        servicesActive = active
        recompute()
    }

    /// The subscription entry takes a stream factory rather than a concrete coordinator: the store depends only on the snapshot stream shape, and tests can push snapshots directly.
    func attach(
        software: @escaping () async -> AsyncStream<SoftwareUpdateSnapshot>,
        remote: @escaping () async -> AsyncStream<DeviceFirmwareRemotePlanSnapshot>,
        workflow: @escaping () async -> AsyncStream<DeviceFirmwareWorkflowSnapshot>
    ) {
        observationTasks.append(Task { [weak self] in
            for await snapshot in await software() {
                guard let self else { return }
                self.applySoftware(snapshot)
            }
        })
        observationTasks.append(Task { [weak self] in
            for await snapshot in await remote() {
                guard let self else { return }
                self.applyRemote(snapshot)
            }
        })
        observationTasks.append(Task { [weak self] in
            for await snapshot in await workflow() {
                guard let self else { return }
                self.applyWorkflow(snapshot)
            }
        })
    }

    private func applySoftware(_ snapshot: SoftwareUpdateSnapshot) {
        var summary = softwareSummary
        summary.phase = snapshot.phase
        summary.availableVersionText = snapshot.available?.version ?? ""
        summary.failureIsRetryable = snapshot.failure?.isRetryable
        if softwareSummary != summary {
            softwareSummary = summary
        }
        availableNotesZh = snapshot.available?.notesZh ?? ""
        availableNotesEn = snapshot.available?.notesEn ?? ""
        recompute()
    }

    private func applyRemote(_ snapshot: DeviceFirmwareRemotePlanSnapshot) {
        if firmwarePlanStatus != snapshot.status {
            firmwarePlanStatus = snapshot.status
        }
        recompute()
    }

    private func applyWorkflow(_ snapshot: DeviceFirmwareWorkflowSnapshot) {
        if workflowWorking != snapshot.isWorking {
            workflowWorking = snapshot.isWorking
        }
        recompute()
    }

    private func recompute() {
        let next = UpdateBadgeArbitration.evaluate(
            servicesActive: servicesActive,
            softwarePhase: softwareSummary.phase,
            remoteStatus: firmwarePlanStatus,
            workflowWorking: workflowWorking)
        if badge != next {
            badge = next
        }
        let nextNotice = UpdateNoticePolicy.evaluate(
            badge: next,
            softwarePhase: softwareSummary.phase,
            availableVersion: softwareSummary.availableVersionText,
            remoteStatus: firmwarePlanStatus)
            .map { UpdateNotice(from: $0, noteTextZh: availableNotesZh, noteTextEn: availableNotesEn) }
        if notice != nextNotice {
            notice = nextNotice
        }
    }
}
