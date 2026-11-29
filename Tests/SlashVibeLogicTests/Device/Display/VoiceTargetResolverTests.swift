import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication

@Suite @MainActor struct VoiceTargetResolverTests {
    private func target(_ id: UInt64, _ sequence: UInt64 = 41) -> USBInputReport.Target {
        .init(taskID: id, snapshotNumber: sequence)
    }
    private func input(_ target: USBInputReport.Target?) -> ScreenInputEvent {
        .init(kind: .key3Down, sequence: 7, sampleMilliseconds: 1100, target: target)
    }

    @Test func aPressWithoutATaskIsOrdinaryDictationAndObservationDoesNotOptIntoVoiceBinding() {
        // Carries a task binding, but the key press did not land on a task: ordinary dictation.
        let presented = VoiceTargetResolver(policy: .presentedDetail)
        presented.record([101: .codexConversation(id: "A")])
        #expect(presented.resolve(input(nil)) == .focusedInput)
        #expect(presented.resolve(nil) == .focusedInput)

        // Under the observation policy the key is never bound even when it carries a task; it always goes to focused input.
        let resolver = VoiceTargetResolver(policy: .focusedInput)
        resolver.record([101: .codexConversation(id: "A")])
        #expect(resolver.resolve(input(target(101))) == .focusedInput)
        #expect(resolver.resolve(input(nil)) == .focusedInput)
        #expect(resolver.resolve(nil) == .focusedInput)
    }

    @Test func latestAppliedPublishWinsAndVanishedTaskDropsOut() {
        let resolver = VoiceTargetResolver(policy: .presentedDetail)
        resolver.record([101: .codexConversation(id: "A")])
        #expect(resolver.resolve(input(target(101))) == .codexConversation(id: "A"))
        // Binding only recognizes the task: a reply update advances the snapshot number.
        #expect(resolver.resolve(input(target(101, 9_000))) == .codexConversation(id: "A"))
        resolver.record([202: .codexConversation(id: "B"), 303: .focusedInput])
        #expect(resolver.resolve(input(target(101))) == .unresolvedDetail)
        #expect(resolver.resolve(input(target(202))) == .codexConversation(id: "B"))
        #expect(resolver.resolve(input(target(303))) == .focusedInput)
        resolver.reset()
        #expect(resolver.resolve(input(target(202))) == .unresolvedDetail)
    }
}
