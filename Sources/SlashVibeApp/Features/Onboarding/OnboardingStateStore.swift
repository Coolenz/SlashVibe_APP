import SlashVibeApplication
import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

/// Step identifiers of the first-launch onboarding. rawValue is persisted to UserDefaults, used to return to the interrupted step after a restart.
/// Onboarding does not require sign-in, so there is no login step; the sign-in entry is at the account position of the main UI.
enum OnboardingStep: String, CaseIterable {
    case permissions
    case agentIntegration
    case hotkeyTrial
    case summary

    var next: OnboardingStep? {
        guard let index = Self.allCases.firstIndex(of: self),
              index + 1 < Self.allCases.count
        else { return nil }
        return Self.allCases[index + 1]
    }

    var previous: OnboardingStep? {
        guard let index = Self.allCases.firstIndex(of: self), index > 0 else { return nil }
        return Self.allCases[index - 1]
    }
}

/// Persisted onboarding state: completion marker + interrupted step (jump back after restart following Screen Recording authorization).
///
/// The project is not live and has no historical compatibility: `isCompleted` can only move forward, with no migration or reset.
/// `RuntimeActivationGate` subscribes to `objectWillChange`, and completion triggers runtime activation.
@MainActor
final class OnboardingStateStore: ObservableObject {
    static let completionStorageKey = AppPreferenceKeys.Onboarding.completed
    static let pendingStepStorageKey = AppPreferenceKeys.Onboarding.pendingStep
    static let accessibilityPromptedStorageKey = AppPreferenceKeys.Onboarding.accessibilityPrompted

    @Published private(set) var isCompleted: Bool
    @Published private(set) var pendingStep: OnboardingStep?
    /// The Accessibility authorization dialog is one-shot: after it has been requested (regardless of result) the system no longer shows it, and the onboarding card switches
    /// to the "Open System Settings" path accordingly. Persisted with the same lifetime as the TCC record; rerunning onboarding does not clear it.
    @Published private(set) var accessibilityPrompted: Bool
    /// Snapshot of Screen Recording authorization at the start of the onboarding session (not written to disk): authorization does not take effect live, and only
    /// "authorization newly obtained within this session" needs a restart prompt; after the restart the new instance's snapshot is already authorized, and the prompt disappears.
    private(set) var screenRecordingGrantedAtLaunch: Bool

    private let defaults: UserDefaults

    init(
        defaults: UserDefaults,
        screenRecordingGrantedAtLaunch: Bool = ScreenRecordingPermissionManager.preflight()
    ) {
        self.defaults = defaults
        self.isCompleted = defaults.bool(forKey: Self.completionStorageKey)
        self.pendingStep = defaults
            .string(forKey: Self.pendingStepStorageKey)
            .flatMap(OnboardingStep.init(rawValue:))
        self.accessibilityPrompted = defaults.bool(forKey: Self.accessibilityPromptedStorageKey)
        self.screenRecordingGrantedAtLaunch = screenRecordingGrantedAtLaunch
    }

    func markAccessibilityPrompted() {
        guard !accessibilityPrompted else { return }
        defaults.set(true, forKey: Self.accessibilityPromptedStorageKey)
        accessibilityPrompted = true
    }

    /// Record the interrupted step: written by the restart button on the permissions page and by every step advance, and restored from it after a cold start.
    func setPendingStep(_ step: OnboardingStep) {
        defaults.set(step.rawValue, forKey: Self.pendingStepStorageKey)
        pendingStep = step
    }

    /// A checkpoint also persists the incomplete route across system-triggered relaunches.
    func saveTutorial(_ snapshot: DeviceTutorialCoordinator.Snapshot) {
        do {
            let data = try JSONEncoder().encode(snapshot)
            defaults.set(data, forKey: AppPreferenceKeys.Onboarding.tutorial)
            defaults.set(false, forKey: Self.completionStorageKey)
        } catch {
            preconditionFailure("Unable to encode onboarding checkpoint: \(error)")
        }
    }
    var savedTutorial: DeviceTutorialCoordinator.Snapshot? {
        defaults.data(forKey: AppPreferenceKeys.Onboarding.tutorial).flatMap { try? JSONDecoder().decode(DeviceTutorialCoordinator.Snapshot.self, from: $0) }
    }
    /// A completed or skipped first run remains distinct from a later tutorial rerun.
    var isFirstRun: Bool { defaults.string(forKey: AppPreferenceKeys.Onboarding.outcome) == nil }

    func finishTutorial(skipped: Bool) {
        defaults.set(skipped ? "skipped" : "completed", forKey: AppPreferenceKeys.Onboarding.outcome)
        defaults.removeObject(forKey: AppPreferenceKeys.Onboarding.tutorial)
        complete()
    }
    func resetForRerun() {
        defaults.removeObject(forKey: AppPreferenceKeys.Onboarding.tutorial)
        defaults.set(false, forKey: Self.completionStorageKey)
        defaults.removeObject(forKey: Self.pendingStepStorageKey)
        pendingStep = nil
        isCompleted = false
        screenRecordingGrantedAtLaunch = ScreenRecordingPermissionManager.preflight()
    }

    func complete() {
        if isFirstRun { defaults.set("completed", forKey: AppPreferenceKeys.Onboarding.outcome) }
        defaults.set(true, forKey: Self.completionStorageKey)
        defaults.removeObject(forKey: Self.pendingStepStorageKey)
        pendingStep = nil
        isCompleted = true
    }
}
