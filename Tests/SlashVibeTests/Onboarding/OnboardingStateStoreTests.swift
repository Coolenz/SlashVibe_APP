import Foundation
import Testing
import SlashVibeApplication
@testable import SlashVibeApp

@Suite("OnboardingStateStore", .serialized)
@MainActor
struct OnboardingStateStoreTests {

    private func makeStore() -> OnboardingStateStore {
        OnboardingStateStore(
            defaults: UserDefaults(suiteName: "onboarding-tests-\(UUID().uuidString)")!
        )
    }

    @Test
    func freshStoreIsIncomplete() {
        let store = makeStore()
        #expect(!store.isCompleted)
        #expect(store.pendingStep == nil)
        #expect(store.isFirstRun)
    }

    /// Screen Recording authorization restart jump-back: pendingStep is persisted and restored in the new instance.
    @Test
    func pendingStepSurvivesRelaunch() throws {
        let defaults = UserDefaults(suiteName: "onboarding-tests-\(UUID().uuidString)")!
        let store = OnboardingStateStore(defaults: defaults)
        store.setPendingStep(.permissions)

        let relaunched = OnboardingStateStore(defaults: defaults)
        #expect(relaunched.pendingStep == .permissions)
        #expect(!relaunched.isCompleted)
    }

    @Test
    func completeClearsPendingStepAndPersists() {
        let defaults = UserDefaults(suiteName: "onboarding-tests-\(UUID().uuidString)")!
        let store = OnboardingStateStore(defaults: defaults)
        store.setPendingStep(.agentIntegration)
        store.complete()

        #expect(store.isCompleted)
        #expect(store.pendingStep == nil)

        let relaunched = OnboardingStateStore(defaults: defaults)
        #expect(relaunched.isCompleted)
        #expect(relaunched.pendingStep == nil)
    }

    @Test
    func resetForRerunReturnsToWizard() {
        let defaults = UserDefaults(suiteName: "onboarding-tests-\(UUID().uuidString)")!
        let store = OnboardingStateStore(defaults: defaults, screenRecordingGrantedAtLaunch: true)
        store.complete()
        store.resetForRerun()

        #expect(!store.isCompleted)
        #expect(store.pendingStep == nil)
        #expect(!store.isFirstRun)

        let relaunched = OnboardingStateStore(defaults: defaults)
        #expect(!relaunched.isCompleted)
        #expect(!relaunched.isFirstRun)
    }

    /// Accessibility dialog one-shot flag: persisted once requested, and not cleared by rerunning onboarding (the TCC decision record remains,
    /// and the system will not prompt again); restored by the new instance.
    @Test
    func accessibilityPromptedPersistsAcrossRerunAndRelaunch() {
        let defaults = UserDefaults(suiteName: "onboarding-tests-\(UUID().uuidString)")!
        let store = OnboardingStateStore(defaults: defaults, screenRecordingGrantedAtLaunch: true)
        #expect(!store.accessibilityPrompted)

        store.markAccessibilityPrompted()
        store.resetForRerun()

        let relaunched = OnboardingStateStore(defaults: defaults)
        #expect(relaunched.accessibilityPrompted)
    }
    @Test
    func permissionRelaunchRestoresIncompleteTutorialAndLaunchSnapshot() throws {
        let suite = "onboarding-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain) }
        defaults.set(true, forKey: OnboardingStateStore.completionStorageKey)
        defaults.setVolatileDomain([OnboardingStateStore.completionStorageKey: false], forName: UserDefaults.argumentDomain)
        let store = OnboardingStateStore(defaults: defaults, screenRecordingGrantedAtLaunch: false)
        let coordinator = DeviceTutorialCoordinator()
        var snapshot = coordinator.snapshot
        snapshot.step = .voice
        snapshot.draft = "Keep my practice text"
        store.saveTutorial(snapshot)
        store.setPendingStep(.permissions)

        // The OS relaunch does not inherit the old process's launch arguments.
        // Removing this special domain leaves CFPreferences' argument cache in
        // newly created defaults instances; replacing it restores the process.
        defaults.setVolatileDomain(previousArguments, forName: UserDefaults.argumentDomain)
        let relaunched = OnboardingStateStore(defaults: defaults, screenRecordingGrantedAtLaunch: true)
        #expect(!store.screenRecordingGrantedAtLaunch)
        #expect(relaunched.screenRecordingGrantedAtLaunch)
        #expect(!relaunched.isCompleted)
        #expect(relaunched.isFirstRun)
        #expect(relaunched.savedTutorial == snapshot)
        #expect(relaunched.pendingStep == .permissions)
    }

    @Test(arguments: [false, true])
    func explicitFinishDistinguishesSkippedOutcomeAndClearsRecoveryState(skipped: Bool) throws {
        let suite = "onboarding-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = OnboardingStateStore(defaults: defaults, screenRecordingGrantedAtLaunch: true)
        store.saveTutorial(DeviceTutorialCoordinator().snapshot)
        store.setPendingStep(.permissions)
        store.finishTutorial(skipped: skipped)

        let restored = OnboardingStateStore(defaults: defaults, screenRecordingGrantedAtLaunch: true)
        #expect(restored.isCompleted)
        #expect(!restored.isFirstRun)
        #expect(restored.savedTutorial == nil)
        #expect(restored.pendingStep == nil)
        #expect(defaults.string(forKey: "onboarding.outcome") == (skipped ? "skipped" : "completed"))
    }

}
