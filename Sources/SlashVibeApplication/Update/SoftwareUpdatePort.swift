import Foundation
import SlashVibeDomain

/// Dependency surface of SoftwareUpdateModel: the real coordinator and the Debug disabled stand-in share this protocol.
public protocol SoftwareUpdatePort: Sendable {
    func snapshot() async -> SoftwareUpdateSnapshot
    func makeSnapshotStream() async -> AsyncStream<SoftwareUpdateSnapshot>
    func check(manual: Bool) async -> SoftwareUpdateSnapshot
    func startDownload() async
    func installNow() async -> AppPackageInstallOutcome?
}
