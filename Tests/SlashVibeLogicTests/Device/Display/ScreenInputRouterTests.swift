import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication

@Suite
@MainActor
struct ScreenInputRouterTests {
    @Test(arguments: [false, true])
    func physicalKeysRecordSendAndCancel(_ chordsEnabled: Bool) async throws {
        var events: [PhysicalControlEventKind] = []
        var physicalInputs: [ScreenPhysicalInputKind] = []
        var chords: [Bool] = []
        var stops = 0
        let chordHandler: @MainActor (Bool) -> Void = { chords.append($0) }
        let router = ScreenInputRouter(contextualHandler: { kind, input in
            events.append(kind)
            if let input { physicalInputs.append(input.kind) }
        }, newConversationChordHandler: chordsEnabled ? chordHandler : nil,
           key3DoubleClickHandler: { stops += 1 })

        router.handle(input(.key1Down, timestamp: 10))
        #expect(events == (chordsEnabled ? [] : [.pushToTalkPressed]))
        router.handle(input(.key1Up, timestamp: 1510))
        #expect(events == [.pushToTalkPressed, .pushToTalkReleased])
        router.handle(input(.key2Down, timestamp: 1520))
        #expect(events == (chordsEnabled
            ? [.pushToTalkPressed, .pushToTalkReleased]
            : [.pushToTalkPressed, .pushToTalkReleased, .pressSecondary]))
        router.handle(input(.key2Up, timestamp: 1530))
        router.handle(input(.key3Down, timestamp: 1540))
        #expect(events == [.pushToTalkPressed, .pushToTalkReleased, .pressSecondary])
        router.handle(input(.key3Up, timestamp: 1550))

        let eventCount: @MainActor () -> Int = { events.count }
        await eventuallyHolds { await MainActor.run { eventCount() >= 4 } }
        #expect(events == [.pushToTalkPressed, .pushToTalkReleased, .pressSecondary, .dismissSelected])
        #expect(physicalInputs == [.key1Down, .key1Up, .key2Down, .key3Down])
        #expect(chords.isEmpty)
        #expect(stops == 0)
        router.reset()
    }

    @Test(arguments: [false, true], [false, true])
    func recordingAndSendChordConsumesSingleKeyActions(_ recordingFirst: Bool, _ recordingReleasedFirst: Bool) {
        var events: [PhysicalControlEventKind] = []
        var chords: [Bool] = []
        let router = ScreenInputRouter(contextualHandler: { kind, _ in
            events.append(kind)
        }, newConversationChordHandler: { chords.append($0) })

        let first: ScreenPhysicalInputKind = recordingFirst ? .key1Down : .key2Down
        let second: ScreenPhysicalInputKind = recordingFirst ? .key2Down : .key1Down
        router.handle(input(first, timestamp: 10))
        router.handle(input(second, timestamp: 20))
        router.handle(input(second, timestamp: 20))
        #expect(chords == [true])
        #expect(events.isEmpty)
        router.handle(input(recordingReleasedFirst ? .key1Up : .key2Up, timestamp: 30))
        #expect(chords == [true])
        router.handle(input(recordingReleasedFirst ? .key2Up : .key1Up, timestamp: 40))
        #expect(chords == [true, false])
        #expect(events.isEmpty)
        router.reset()
    }

    @Test
    func cancelKeySuppressesPendingRecordingAndSend() async throws {
        var events: [PhysicalControlEventKind] = []
        var chords: [Bool] = []
        let router = ScreenInputRouter(contextualHandler: { kind, _ in
            events.append(kind)
        }, newConversationChordHandler: { chords.append($0) })

        router.handle(input(.key1Down, timestamp: 10))
        router.handle(input(.key3Down, timestamp: 20))
        router.handle(input(.key3Up, timestamp: 30))
        router.handle(input(.key1Up, timestamp: 40))
        let eventCount: @MainActor () -> Int = { events.count }
        await eventuallyHolds { await MainActor.run { eventCount() >= 1 } }
        #expect(events == [.dismissSelected])

        router.handle(input(.key2Down, timestamp: 50))
        router.handle(input(.key3Down, timestamp: 60))
        router.handle(input(.key3Up, timestamp: 70))
        router.handle(input(.key2Up, timestamp: 80))
        await eventuallyHolds { await MainActor.run { eventCount() >= 2 } }
        #expect(events == [.dismissSelected, .dismissSelected])
        #expect(chords.isEmpty)
        router.reset()
    }

    @Test
    func deduplicatesButtonsAndBalancesPushToTalkOnReset() {
        var events: [PhysicalControlEventKind] = []
        let router = ScreenInputRouter { events.append($0) }

        let key1Down = input(.key1Down, timestamp: 1)
        router.handle(key1Down)
        router.handle(key1Down)
        router.handle(input(.key2Down, timestamp: 2))
        router.handle(input(.key2Down, timestamp: 2))
        router.reset()

        #expect(events == [.pushToTalkPressed, .pressSecondary, .pushToTalkReleased])
    }

    @Test
    func connectionResetDropsHeldSendUntilAFreshPress() async throws {
        var events: [PhysicalControlEventKind] = []
        let router = ScreenInputRouter(
            contextualHandler: { kind, _ in events.append(kind) },
            newConversationChordHandler: { _ in }
        )
        router.handle(input(.key2Down, timestamp: 10))
        #expect(events.isEmpty)
        router.reset()
        router.handle(input(.key2Up, timestamp: 20))
        // wait-exempt: a quiet period: no event arrives for 250 ms after reset drops the held send key.
        for _ in 0..<25 where events.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(events.isEmpty)
        router.handle(input(.key2Down, timestamp: 30))
        #expect(events.isEmpty)
        router.handle(input(.key2Up, timestamp: 40))
        #expect(events == [.pressSecondary])
    }

    private func input(
        _ kind: ScreenPhysicalInputKind,
        timestamp: UInt32
    ) -> ScreenInputEvent {
        ScreenInputEvent(
            kind: kind,
            sequence: UInt8(clamping: timestamp),
            sampleMilliseconds: timestamp
        )
    }
}
