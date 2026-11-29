import Foundation

/// The device service (runtime subprocess) keeps failing to start: the device just looks "not connected" and the user has no way to tell why,
/// so a one-time explanation is shown, then dismissed once it is up. The cause (missing executable, attach timeout) goes into technical details, for developers.
@MainActor
enum DeviceServiceNotice {
    private static let key = "device.service.down"

    static func update(_ notices: NoticeCenter, healthy: Bool, reason: String?) {
        guard !healthy else {
            notices.resolve(key)
            return
        }
        notices.post(key: key, page: "",
                     NoticeCenter.Content(level: .error, icon: .asset("V2Monitor"),
                                          sourceName: L10n.Notices.Device.kind, sourceKind: L10n.Notices.Device.kind,
                                          title: L10n.Notices.Device.serviceDownTitle,
                                          body: L10n.Notices.Device.serviceDownBody,
                                          technicalDetail: reason))
    }
}
