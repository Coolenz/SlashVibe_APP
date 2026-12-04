import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Invalid frame matrix — reject + readable diagnostics, no degrading (design/reduction.md "Activity").
///
/// Invariant: an unknown kind, a missing required field, or an undecodable payload is always **rejected as a whole frame** with a readable
/// reason recorded (frameID + diagnostics, without the raw payload); degrading to `.described` to mask a contract error is forbidden.
///
/// fixture: `fixtures/conformance/<provider>/t5-invalid-frames.*`, a matrix of bad frames built from real frames by deleting fields /
/// changing event names (empty object, unknown event name, missing turn/prompt or tool_use_id,
/// non-JSON; Claude additionally includes AskUserQuestion missing structured questions).
@Suite struct T5InvalidFrameMatrixTests {

    private static let scenario = "t5-invalid-frames"

    @Test(arguments: ["codex", "claude"])
    func everyMalformedFrameIsRejectedWithDistinctDiagnosis(provider: String) throws {
        let binding = ConformanceHarness.binding(provider)
        let frames = try ConformanceHarness.frames(provider: binding.name, scenario: Self.scenario)
        #expect(frames.count >= 4)

        let result = ConformanceHarness.replay(
            frames: frames,
            order: Array(frames.indices),
            adapter: binding.adapter
        )

        // All rejected, zero delivered: an invalid frame must not produce any observation (including the .described degradation)
        #expect(result.rejections.count == frames.count)
        #expect(result.all.isEmpty)

        // Every rejection carries readable diagnostics; the matrix covers several distinct failure categories
        for rejection in result.rejections {
            #expect(rejection.frameID.hasPrefix("\(Self.scenario)#"))
            #expect(rejection.reason.isEmpty == false)
        }
        #expect(Set(result.rejections.map(\.reason)).count >= 4)
    }
}
