import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// An ambient frame lacking the identity anchor is ignored as a whole frame and builds no card (providers.md pitfall A3).
///
/// The Codex app's ambient suggestion background session does not write a rollout, and its hook frames never carry
/// `transcript_path`; all events of a real session always carry it. Invariant: such frames are **ignored with an empty list** (not rejected), producing no session card or approval request.
///
/// Currently registered only for Codex: the filtering logic is Codex adapter behavior; whether to register Claude's background session shape is to be decided after
/// field evidence.
///
/// fixture: `fixtures/conformance/codex/t3-ambient-frame.*` — frame 0 is a real UPS
/// (carrying `transcript_path`, creates the session); frame 1 is a real approval frame with `transcript_path` removed
/// (a synthetic ambient shape).
@Suite struct T3AmbientFrameFilterTests {

    @Test
    func ambientFrameWithoutIdentityAnchorIsIgnoredNotRejected() throws {
        let frames = try ConformanceHarness.frames(provider: "codex", scenario: "t3-ambient-frame")
        #expect(frames.count == 2)

        let (steps, rejections) = ConformanceHarness.replayThroughReducer(
            frames: frames,
            adapter: ConformanceHarness.binding("codex").adapter
        )

        // Ignoring the whole frame ≠ rejecting: no rejection record is produced
        #expect(rejections.isEmpty)
        #expect(steps.count == 2)

        // Frame 0 creates the session normally; frame 1 (ambient approval shape) must not produce a ghost approval card
        let final = try #require(steps[1].registry.presentPresences.values.first)
        #expect(final.inputInbox.pendingApprovals.isEmpty)
    }
}
