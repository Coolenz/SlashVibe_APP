import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeApplication
import Testing

@Suite
struct DeviceFirmwareVersionPolicyTests {
    private func p4Image(_ version: String) -> DeviceFirmwareImageMetadata {
        .init(target: .p4, productID: "p4", version: version, byteCount: 1, sha256: "test")
    }

    private func p4Observation(version: String?) -> DeviceFirmwareUpdateSnapshot {
        var snapshot = DeviceFirmwareUpdateSnapshot(target: .p4)
        snapshot.inspection = .init(
            observation: .init(bindingGeneration: .init(rawValue: 1), applicationName: "lvgl_demo_v9", version: version,
                               runningPartition: "ota_0", configuredPartition: "ota_0", health: nil),
            deviceIdentity: nil, endpointStatus: nil)
        return snapshot
    }

    private func micImage(_ target: DeviceFirmwareTarget, revision: UInt32?) -> DeviceFirmwareImageMetadata {
        .init(target: target, productID: "test", version: "9.0.0.0", revision: revision, byteCount: 1, sha256: "test")
    }

    private func mic(revision: UInt32, state: UInt8 = 0, detail: UInt8 = 0, offset: Int = 0) -> MicFirmwareObservation {
        .init(state: state, detail: detail, nextOffset: offset, maximumChunkSize: 192, revision: revision)
    }

    private func micObservation(_ target: DeviceFirmwareTarget, _ observation: MicFirmwareObservation?) -> DeviceFirmwareUpdateSnapshot {
        var snapshot = DeviceFirmwareUpdateSnapshot(target: target)
        snapshot.observation = observation
        return snapshot
    }

    // MARK: P4

    /// Candidate newer than reported → install; reported same version or newer → no re-flash, no downgrade.
    @Test(arguments: [
        ("0.3.10", "0.3.9", DeviceFirmwareInstallDecision.install),
        ("0.4.0", "0.3.99", .install),
        ("1.0.0", "0.99.99", .install),
        ("0.3.9", "0.3.10", .alreadyCurrent),
        ("0.3.99", "0.4.0", .alreadyCurrent),
        ("0.99.99", "1.0.0", .alreadyCurrent),
        ("0.3.54", "0.3.54", .alreadyCurrent),
    ])
    func p4InstallsWhenCandidateIsNewerAndSkipsWhenOlderOrSame(
        candidate: String, running: String, expected: DeviceFirmwareInstallDecision
    ) throws {
        #expect(try DeviceFirmwareVersionPolicy.decision(
            image: p4Image(candidate), observation: p4Observation(version: running)) == expected)
    }

    /// Reported version missing or unparsable = version unknown → install (flashing is allowed as long as the device is online; what is owed is decided by the planning layer from the local record).
    /// "noInspection" = never actually read, judged the same as a reported absence.
    @Test(arguments: ["missing", "unknown", "0.3", "0.3.54-test", "", "1.0.0.1", "noInspection"])
    func p4UnknownRunningVersionInstalls(running: String) throws {
        let observation: DeviceFirmwareUpdateSnapshot
        if running == "noInspection" {
            observation = .init(target: .p4)
        } else {
            observation = p4Observation(version: running == "missing" ? nil : running)
        }
        #expect(try DeviceFirmwareVersionPolicy.decision(image: p4Image("0.3.54"), observation: observation) == .install)
    }

    /// An invalid version of the candidate image itself is an image contract problem; it throws explicitly instead of letting it through.
    @Test(arguments: ["newest", "", "1.0.0-beta", "1.0.0.1", "0.3"])
    func malformedP4CandidateIsRejected(candidate: String) {
        #expect(throws: DeviceFirmwareUpdateError.self) {
            try DeviceFirmwareVersionPolicy.decision(image: p4Image(candidate), observation: p4Observation(version: "0.0.1"))
        }
    }

    // MARK: Anti-reflash gate for single-target direct install (applies only when the reported version is parsable)

    @Test(arguments: [
        ("0.3.10", "0.3.9", true), ("0.4.0", "0.3.99", true),
        ("0.3.54", "0.3.54", false), ("0.3.54", "0.3.55", false), ("0.99.99", "1.0.0", false),
        ("newest", "0.3.54", false), ("0.3.54", "not-a-version", false),
    ])
    func requireNewerGateAcceptsOnlyStrictlyNewer(
        candidate: String, running: String, passes: Bool
    ) throws {
        if passes {
            try DeviceFirmwareVersionPolicy.requireNewerP4(candidate: candidate, running: running)
        } else {
            #expect(throws: DeviceFirmwareUpdateError.self) {
                try DeviceFirmwareVersionPolicy.requireNewerP4(candidate: candidate, running: running)
            }
        }
    }

    // MARK: TX / RX

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func revisionsCompareUnsignedAcrossByteAndSignedBoundaries(target: DeviceFirmwareTarget) throws {
        for (old, new) in [(UInt32(0x010000FF), UInt32(0x01000100)), (0x7FFFFFFF, 0x80000000), (0xFFFFFFFE, 0xFFFFFFFF)] {
            #expect(try DeviceFirmwareVersionPolicy.decision(
                image: micImage(target, revision: new), observation: micObservation(target, mic(revision: old))) == .install)
            #expect(try DeviceFirmwareVersionPolicy.decision(
                image: micImage(target, revision: old), observation: micObservation(target, mic(revision: new))) == .alreadyCurrent)
        }
    }

    /// revision 0 / no observation / non-idle state all count as "running version unknown" → install; the idle check before installing belongs to installMic.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx], ["missing", "zero", "busy", "detail", "offset"])
    func unknownMicRunningVersionInstalls(target: DeviceFirmwareTarget, defect: String) throws {
        let observation: MicFirmwareObservation? = defect == "missing" ? nil : mic(
            revision: defect == "zero" ? 0 : 1,
            state: defect == "busy" ? 2 : 0, detail: defect == "detail" ? 1 : 0, offset: defect == "offset" ? 32 : 0)
        #expect(try DeviceFirmwareVersionPolicy.decision(
            image: micImage(target, revision: 9), observation: micObservation(target, observation)) == .install)
    }

    /// A candidate with no usable revision, or a candidate and a reported value for different targets, is a contract problem and explicitly rejected.
    @Test
    func micCandidateWithoutRevisionOrWithWrongTargetIsRejected() {
        for target in [DeviceFirmwareTarget.tx, .rx] {
            #expect(throws: DeviceFirmwareUpdateError.self) {
                try DeviceFirmwareVersionPolicy.decision(
                    image: micImage(target, revision: nil), observation: micObservation(target, mic(revision: 1)))
            }
            #expect(throws: DeviceFirmwareUpdateError.self) {
                try DeviceFirmwareVersionPolicy.decision(
                    image: micImage(target, revision: 0), observation: micObservation(target, mic(revision: 1)))
            }
        }
        #expect(throws: DeviceFirmwareUpdateError.self) {
            try DeviceFirmwareVersionPolicy.decision(
                image: micImage(.tx, revision: 9), observation: micObservation(.p4, mic(revision: 1)))
        }
    }

    @Test
    func numericRevisionIsAuthoritativeOverDisplayVersion() throws {
        let image = DeviceFirmwareImageMetadata(target: .tx, productID: "test", version: "99.99.99.99",
            revision: 9, byteCount: 1, sha256: "test")
        #expect(try DeviceFirmwareVersionPolicy.decision(image: image, observation: micObservation(.tx, mic(revision: 10))) == .alreadyCurrent)
    }
}
