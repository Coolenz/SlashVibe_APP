import Foundation

/// Check result manifest. app == nil = no software update; deviceSets empty or absent = no device firmware distribution.
/// The client takes only the first combination of deviceSets (server contract: order is recommendation priority, no reordering, no splicing across combinations).
public struct UpdateManifest: Sendable, Equatable, Codable {
    public let app: AppUpdateEntry?
    public let deviceSets: [DeviceFirmwareReleaseSet]

    public init(app: AppUpdateEntry?, deviceSets: [DeviceFirmwareReleaseSet]) {
        self.app = app
        self.deviceSets = deviceSets
    }

    private enum CodingKeys: String, CodingKey {
        case app, deviceSets
    }

    /// Software update and device firmware share this one manifest: a missing `deviceSets` key means only that there is no firmware distribution
    /// and must not make the whole manifest fail to decode and drag down software update.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        app = try container.decodeIfPresent(AppUpdateEntry.self, forKey: .app)
        deviceSets = try container.decodeIfPresent([DeviceFirmwareReleaseSet].self, forKey: .deviceSets) ?? []
    }
}
