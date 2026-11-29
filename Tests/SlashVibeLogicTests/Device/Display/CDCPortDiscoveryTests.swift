import Foundation
import Testing
@testable import SlashVibeDeviceRuntimeCore

/// Admission rules for CDC serial-port discovery candidates: primary candidates are admitted by the VID/PID traced via IOKit (normal app first,
/// Recovery later), and the old firmware's name matching is only a fallback to fill gaps. Source of the discovery contract: the firmware repo
/// the Mac-side USB integration guide in the firmware repo's 11.23 refactor docs, "Development entry points and acceptance boundaries".
@Suite struct CDCPortDiscoveryTests {

    private func dashboard(_ path: String) -> CDCPortCandidate {
        CDCPortCandidate(path: path, vendorID: 0x303A, productID: 0x40A2, productName: "SlashVibe V1")
    }

    private func recovery(_ path: String) -> CDCPortCandidate {
        CDCPortCandidate(path: path, vendorID: 0x303A, productID: 0x40A2, productName: "SlashVibe-Recovery")
    }

    @Test
    func matchedCandidatesAreKeptInOrder() {
        let paths = CDCPortDiscovery.filterCandidatePaths(
            serialCandidates: [
                CDCPortCandidate(path: "/dev/cu.usbmodemA1B2C3D4E5F6"),
                dashboard("/dev/cu.usbmodem0001"),
                CDCPortCandidate(path: "/dev/cu.usbmodemXXXX", vendorID: 0x05AC, productID: 0x1234, productName: "Other"),
            ],
            legacyGlobPaths: []
        )
        #expect(paths == ["/dev/cu.usbmodem0001"])
    }

    @Test
    func dashboardSortsBeforeRecovery() {
        let paths = CDCPortDiscovery.filterCandidatePaths(
            serialCandidates: [recovery("/dev/cu.usbmodem0002"), dashboard("/dev/cu.usbmodem0001")],
            legacyGlobPaths: []
        )
        #expect(paths == ["/dev/cu.usbmodem0001", "/dev/cu.usbmodem0002"])
    }

    @Test
    func unknownIdentityCandidatesAreDropped() {
        let paths = CDCPortDiscovery.filterCandidatePaths(
            serialCandidates: [CDCPortCandidate(path: "/dev/cu.usbmodem0001")],
            legacyGlobPaths: []
        )
        #expect(paths.isEmpty)
    }

    @Test(arguments: [
        (
            true,
            ["/dev/cu.usbmodem0001", "/dev/cu.usbmodemSLASHVIBE_11", "/dev/cu.Bluetooth-Incoming-Port"],
            ["/dev/cu.usbmodem0001", "/dev/cu.usbmodemSLASHVIBE_11"]
        ),
        (
            false,
            ["/dev/cu.usbmodemSLASHVIBE_11", "/dev/cu.usbmodem0123"],
            ["/dev/cu.usbmodemSLASHVIBE_11"]
        ),
    ])
    func legacyFallbackAppendsUnseenPathsOnly(
        hasDashboardCandidate: Bool,
        legacyGlobPaths: [String],
        expected: [String]
    ) {
        let paths = CDCPortDiscovery.filterCandidatePaths(
            serialCandidates: hasDashboardCandidate ? [dashboard("/dev/cu.usbmodem0001")] : [],
            legacyGlobPaths: legacyGlobPaths
        )
        #expect(paths == expected)
    }
}
