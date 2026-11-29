import Foundation
import SlashVibeDomain
import Testing

/// `AgentPresenceClaim.persistedObservations`: the mapping contract of the "discovery => actionable" funnel:
/// started / descriptor use the session's real start time, jumpAnchor / surface use the discovery time,
/// `heldWithoutAnchor` produces no anchor observation, `surface == .unknown` produces no ownership observation;
/// a later absent -> present upgrade reuses the same anchor construction entry.
@Suite struct AgentPresenceClaimTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "thread-1")
    private let startedAt = Date(timeIntervalSince1970: 1_783_000_000)
    private let observedAt = Date(timeIntervalSince1970: 1_783_000_030)
    private let anchor = JumpAnchor.application(.codexThread(id: "thread-1"))

    @Test
    func anchorableClaimEmitsPairedStartedDescriptorAnchor() {
        let claim = AgentPresenceClaim(
            sessionID: sessionID,
            operability: .anchorable(anchor),
            descriptor: SessionDescriptorObservation(title: "T", workingDirectory: "/p"),
            occurredAt: startedAt)

        let observations = claim.persistedObservations(observedAt: observedAt)

        #expect(observations.map(\.payload) == [
            .session(.started),
            .session(.descriptor(SessionDescriptorObservation(title: "T", workingDirectory: "/p"))),
            .session(.jumpAnchor(anchor)),
        ])
        // occurredAt convention: started / descriptor = session's real start time,
        // jumpAnchor = discovery time (the anchor is a declaration at discovery time).
        #expect(observations[0].occurredAt == startedAt)
        #expect(observations[1].occurredAt == startedAt)
        #expect(observations[2].occurredAt == observedAt)
        #expect(observations.allSatisfy { $0.observedAt == observedAt })
        #expect(observations.allSatisfy { $0.evidence == .persistedRecord })
        #expect(observations.allSatisfy { $0.sessionID == sessionID })
    }

    /// Two kinds of "omitted input produces no observation": no meta fields (descriptor nil) waits for the tail line to fill in;
    /// a live hold without an exact target (`heldWithoutAnchor`) is perceivable but not exactly jumpable — no dead anchor is constructed.
    @Test(arguments: ["nilDescriptor", "heldWithoutAnchor"])
    func omittedInputsProduceNoObservation(scenario: String) {
        let isNilDescriptor = scenario == "nilDescriptor"
        let claim = AgentPresenceClaim(
            sessionID: sessionID,
            operability: isNilDescriptor ? .anchorable(anchor) : .heldWithoutAnchor,
            descriptor: isNilDescriptor
                ? nil
                : SessionDescriptorObservation(title: "T", workingDirectory: "/p"),
            occurredAt: startedAt)

        let observations = claim.persistedObservations(observedAt: observedAt)

        let expected: [AgentObservationPayload] = isNilDescriptor
            ? [
                .session(.started),
                .session(.jumpAnchor(anchor)),
            ]
            : [
                .session(.started),
                .session(.descriptor(SessionDescriptorObservation(title: "T", workingDirectory: "/p"))),
            ]
        #expect(observations.map(\.payload) == expected)
    }

    @Test
    func surfaceClaimAppendsSurfaceObservationWithDiscoveryTimestamp() {
        // Ownership and anchor are both declarations at discovery time: occurredAt uses the discovery time; emit carries only determined values
        //(the exact-array assertion with default .unknown in the example above proves unknown produces no ownership observation).
        let claim = AgentPresenceClaim(
            sessionID: sessionID,
            operability: .anchorable(anchor),
            descriptor: SessionDescriptorObservation(title: "T", workingDirectory: "/p"),
            surface: .gui,
            occurredAt: startedAt)

        let observations = claim.persistedObservations(observedAt: observedAt)

        #expect(observations.map(\.payload) == [
            .session(.started),
            .session(.descriptor(SessionDescriptorObservation(title: "T", workingDirectory: "/p"))),
            .session(.jumpAnchor(anchor)),
            .session(.surface(.gui)),
        ])
        #expect(observations[3].occurredAt == observedAt)
        #expect(observations[3].observedAt == observedAt)
        #expect(observations[3].evidence == .persistedRecord)
    }
}
