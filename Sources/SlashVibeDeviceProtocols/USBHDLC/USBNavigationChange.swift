import Foundation

/// Address 1 `0x1a` navigation change: when a binding is established or the page or detail task switches, the device reports the current page.
/// Focus, counts and scroll position are not included. A detail page carries the task number and the snapshot number the user saw at the time; other pages have both as zero.
/// Firmware: `retry_pending_navigation` in `components/sv_hostlink/src/session/slashvibe_hostlink.c`.
public struct USBNavigationChange: Sendable, Equatable {
    /// Type, page, detail task number and seen snapshot number.
    public static let bodyLength = 18

    public let page: DisplayNavigationState.Page
    public let detailTaskID: UInt64
    public let viewedSnapshotNumber: UInt64

    /// Parses the body of one navigation change frame on address 1. Returns nil when the type, length or the correspondence between page and task number does not match.
    public init?(body: Data) {
        let body = Data(body)
        guard body.first == USBDeviceBusinessType.navigationChange.rawValue,
              body.count == Self.bodyLength,
              let page = DisplayNavigationState.Page(rawValue: body[1]),
              let detailTaskID = USBBinaryCodec.readUInt64(body, offset: 2),
              let viewedSnapshotNumber = USBBinaryCodec.readUInt64(body, offset: 10) else { return nil }
        switch page {
        case .detail:
            guard detailTaskID != 0, viewedSnapshotNumber != 0 else { return nil }
        case .list, .token, .settings, .diagnostics:
            guard detailTaskID == 0, viewedSnapshotNumber == 0 else { return nil }
        }
        self.page = page
        self.detailTaskID = detailTaskID
        self.viewedSnapshotNumber = viewedSnapshotNumber
    }

    public var state: DisplayNavigationState {
        DisplayNavigationState(
            page: page, detailTaskID: detailTaskID, viewedSnapshotNumber: viewedSnapshotNumber)
    }
}
