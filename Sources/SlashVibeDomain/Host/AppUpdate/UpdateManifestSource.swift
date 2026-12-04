import Foundation

/// Manifest fetch port. The Infrastructure adapter implements it and translates errors at the boundary; the 401 refresh retry is handled by the
/// existing AuthenticatedURLSession, and Domain is unaware of authentication.
public protocol UpdateManifestSource: Sendable {
    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest
}
