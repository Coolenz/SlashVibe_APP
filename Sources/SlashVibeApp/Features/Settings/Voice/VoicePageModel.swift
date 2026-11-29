import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure

struct VoicePageUIState: Equatable {
    enum UsageLoadState: Equatable {
        case loading
        case loaded
        case failed
    }

    var monthlyUsageDuration: TimeInterval
    var hasMonthlyUsage = false
    var usageLoadState: UsageLoadState = .loading
    /// Backend capabilities (option source); nil = not yet loaded successfully, and the UI falls back to stored values
    var caps: SpeechCapabilities?

    static let initial = VoicePageUIState(monthlyUsageDuration: 0, caps: nil)
}

@MainActor
final class VoicePageModel: ObservableObject {
    @Published private(set) var uiState: VoicePageUIState

    private let usageStatsStore: any UsageStatsStore
    private let capabilitiesProvider: any SpeechCapabilitiesSource
    private let speechSettings: SpeechSettingsStore
    private let calendar: Calendar
    private let clock: () -> Date
    private var refreshGeneration = 0
    private var usageMonth: Date?

    init(
        usageStatsStore: any UsageStatsStore,
        capabilitiesProvider: any SpeechCapabilitiesSource,
        speechSettings: SpeechSettingsStore,
        uiState: VoicePageUIState = .initial,
        calendar: Calendar = .current,
        clock: @escaping () -> Date = { Date() }
    ) {
        self.usageStatsStore = usageStatsStore
        self.capabilitiesProvider = capabilitiesProvider
        self.speechSettings = speechSettings
        self.uiState = uiState
        self.calendar = calendar
        self.clock = clock
    }

    func load() async {
        await refresh()
    }

    var monthlyUsageText: String {
        if uiState.usageLoadState == .loading {
            return CreatorCopy.monthlyUsageLoading
        }
        guard uiState.hasMonthlyUsage else { return CreatorCopy.monthlyUsageUnavailable }
        let duration = VoiceUsageDurationFormatter.formatMonthlyUsage(duration: uiState.monthlyUsageDuration)
        return uiState.usageLoadState == .failed
            ? duration + " · " + CreatorCopy.monthlyUsageNotRefreshed
            : duration
    }

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let monthStart = calendar.dateInterval(of: .month, for: clock())?.start
        var loadingState = uiState
        if usageMonth != monthStart {
            loadingState.hasMonthlyUsage = false
            loadingState.monthlyUsageDuration = 0
        }
        loadingState.usageLoadState = .loading
        uiState = loadingState

        if let monthStart {
            do {
                let stats = try await usageStatsStore.monthlyStats(at: monthStart)
                guard generation == refreshGeneration else { return }
                usageMonth = monthStart
                var state = uiState
                state.monthlyUsageDuration = stats.voiceTotalDuration
                state.hasMonthlyUsage = true
                state.usageLoadState = .loaded
                uiState = state
            } catch {
                guard generation == refreshGeneration else { return }
                var state = uiState
                state.usageLoadState = .failed
                uiState = state
            }
        } else {
            var state = uiState
            state.usageLoadState = .failed
            uiState = state
        }

        if let caps = try? await capabilitiesProvider.load() {
            guard generation == refreshGeneration else { return }
            reconcileStoredSelection(against: caps)
            var state = uiState
            state.caps = caps
            uiState = state
        }
    }

    /// After caps load, reconcile the persisted selected values: clear asrModel/polishModel if they are not in caps.
    /// Executed only when caps loaded successfully; when caps are missing the stored values are kept as a fallback (it is unknown what is valid).
    /// The context switches save the user's preference; system permissions are checked by the capture adapter, and refresh does not write them back to off.
    private func reconcileStoredSelection(against caps: SpeechCapabilities) {
        let knownAsrModels = caps.asrProviders.flatMap(\.models)
        let knownPolishModels = caps.polishProviders.flatMap(\.models)
        let storedAsr = speechSettings.asrModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !storedAsr.isEmpty, !knownAsrModels.contains(storedAsr) {
            speechSettings.setAsrModel("")
        }
        let storedPolish = speechSettings.polishModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !storedPolish.isEmpty, !knownPolishModels.contains(storedPolish) {
            speechSettings.setPolishModel("")
        }
    }

    /// AX context sub-switch: turning it on strongly depends on Accessibility authorization — if not authorized, first show the system authorization window;
    /// it is persisted as on only after authorization succeeds, and on denial/failure it stays off (the UI switch bounces back). Turning off has no authorization semantics and is persisted directly.
    func setUseAXContext(_ enabled: Bool) {
        guard enabled else {
            speechSettings.setUseAXApplicationContext(false)
            return
        }
        if AccessibilityPermissionManager.isTrusted() {
            speechSettings.setUseAXApplicationContext(true)
            return
        }
        _ = AccessibilityPermissionManager.requestTrustIfNeeded()
        // The authorization window is system-level; the result flows back through polling/reconciliation and is not awaited here.
    }

    /// OCR context sub-switch: turning it on strongly depends on Screen Recording authorization — if not authorized, first show the system authorization;
    /// it is persisted as on only after authorization succeeds, and on denial/failure it stays off (the UI switch bounces back). Authorization does not take effect live and requires a restart.
    /// CGRequestScreenCaptureAccess waits synchronously for the user to click the system dialog, and is detached to run off the main thread,
    /// so the app UI is not frozen while the dialog is pending.
    private var requestingScreenRecordingPermission = false

    func setUseOCRContext(_ enabled: Bool) {
        guard enabled else {
            speechSettings.setUseScreenOCRContext(false)
            return
        }
        guard !requestingScreenRecordingPermission else { return }
        if ScreenRecordingPermissionManager.preflight() {
            speechSettings.setUseScreenOCRContext(true)
            return
        }
        requestingScreenRecordingPermission = true
        Task { [weak self] in
            guard let self else { return }
            let granted = await Task.detached(priority: .userInitiated) {
                ScreenRecordingPermissionManager.request()
            }.value
            self.requestingScreenRecordingPermission = false
            if granted {
                self.speechSettings.setUseScreenOCRContext(true)
            }
        }
    }
}
