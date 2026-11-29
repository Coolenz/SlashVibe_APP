import AppKit
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain

enum SoftwareUpdateAction { case check, download, install }

@MainActor
final class SoftwareUpdateModel: ObservableObject {
    struct UIState: Equatable {
        var snapshot = SoftwareUpdateSnapshot()
        var isHydrated = false
        var actionErrorMessage: String?

        var isBusy: Bool { snapshot.isBusy }
        /// Manual check is grayed out during installing / installed (not restarted): new-version prompts are suppressed in that window.
        var isCheckSuppressed: Bool {
            snapshot.phase == .installing || snapshot.phase == .installed
        }
        var canCheck: Bool { isHydrated && !isBusy && !isCheckSuppressed }
        var canDownload: Bool {
            isHydrated && (snapshot.phase == .available || snapshot.phase == .idle)
                && snapshot.available != nil && !isBusy
        }
        var canInstall: Bool { isHydrated && snapshot.phase == .readyToInstall && !isBusy }
    }

    @Published private(set) var uiState = UIState()
    private let coordinator: any SoftwareUpdatePort
    private var streamTask: Task<Void, Never>?

    init(coordinator: any SoftwareUpdatePort) {
        self.coordinator = coordinator
    }

    func perform(_ action: SoftwareUpdateAction) {
        Task { await Task.yield(); await execute(action) }
    }

    func start() async {
        streamTask = Task { [weak self, coordinator] in
            for await snapshot in await coordinator.makeSnapshotStream() {
                guard let self else { return }
                var value = self.uiState
                value.snapshot = snapshot
                value.isHydrated = true
                value.actionErrorMessage = nil
                self.uiState = value
            }
        }
        await hydrate()
    }

    private func hydrate() async {
        var value = uiState
        value.snapshot = await coordinator.snapshot()
        value.isHydrated = true
        uiState = value
    }

    func execute(_ action: SoftwareUpdateAction) async {
        switch action {
        case .check:
            guard uiState.canCheck else { return }
            await coordinator.check(manual: true)
        case .download:
            guard uiState.canDownload else { return }
            await coordinator.startDownload()
        case .install:
            guard uiState.canInstall else { return }
            _ = await coordinator.installNow()
        }
        await hydrate()
    }

    func revealManualDragInFinder() {
        guard let url = uiState.snapshot.manualDragAppURL else { return }
        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
    }
}
