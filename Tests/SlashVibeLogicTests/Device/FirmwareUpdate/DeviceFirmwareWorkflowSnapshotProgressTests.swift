import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct DeviceFirmwareWorkflowSnapshotProgressTests {
    /// Rules of the unified progress: unknown weight is nil, the download segment takes half, a target switch does not zero, 1.0 on completion,
    /// over-reporting by the protocol layer is clipped to the weight, and the P4 weight includes the assets bytes in the preflight metadata.
    @Test(arguments: [
        ("unknownWeights", nil as Double?),
        ("downloadHalf", 0.5),
        ("targetSwitch", 0.875),
        ("completed", 1.0),
        ("clamped", 1.0),
        ("p4Weights", 1.0),
    ])
    func unifiedProgress(scenario: String, expected: Double?) {
        var snapshot = DeviceFirmwareWorkflowSnapshot()
        switch scenario {
        case "unknownWeights":
            snapshot.plannedTargets = [.tx, .rx]
            snapshot.currentTarget = .tx
        case "downloadHalf":
            // Download done, transfer not started: 100 / (100*2) = 0.5
            snapshot.plannedTargets = [.rx]
            snapshot.packageByteWeights = [.rx: 100]
            snapshot.downloadedBytesByTarget = [.rx: 100]
        case "targetSwitch":
            // Switching the target does not zero: completed targets keep full weight, in-progress targets accumulate by the current transfer progress.
            // (100 download tx + 100 download rx + 100 transfer tx + 50 transfer rx) / (200*2) = 0.875
            snapshot.plannedTargets = [.tx, .rx]
            snapshot.completedTargets = [.tx]
            snapshot.currentTarget = .rx
            snapshot.packageByteWeights = [.tx: 100, .rx: 100]
            snapshot.downloadedBytesByTarget = [.tx: 100, .rx: 100]
            snapshot.currentUpdate = .init(target: .rx)
            snapshot.currentUpdate?.progress = .init(completedByteCount: 50, totalByteCount: 100)
        case "completed":
            snapshot.plannedTargets = [.tx, .rx]
            snapshot.completedTargets = [.tx, .rx]
            snapshot.packageByteWeights = [.tx: 100, .rx: 100]
            snapshot.downloadedBytesByTarget = [.tx: 100, .rx: 100]
        case "clamped":
            // Transfer progress beyond the weight (over-reported by the protocol layer) is clipped to the weight, so the unified progress stays in range.
            snapshot.plannedTargets = [.rx]
            snapshot.currentTarget = .rx
            snapshot.packageByteWeights = [.rx: 100]
            snapshot.downloadedBytesByTarget = [.rx: 100]
            snapshot.currentUpdate = .init(target: .rx)
            snapshot.currentUpdate?.progress = .init(completedByteCount: 150, totalByteCount: 100)
        default:
            // preflight metadata: image 300 + assets 200
            snapshot.plannedTargets = [.p4]
            snapshot.completedTargets = [.p4]
            snapshot.packageByteWeights = [.p4: 500]
            snapshot.downloadedBytesByTarget = [.p4: 500]
        }
        #expect(snapshot.unifiedProgress == expected)
    }
}
