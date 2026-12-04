import Foundation

/// Classification of plugin manifest read failures. A single plugin failure only drops that plugin and does not drag down the others in the scan result
/// (ADR 0007 decision 5: onboarding bar = one folder + one manifest + one executable entry,
/// a bad plugin is reported as an independent result).
public enum DevicePluginManifestError: Error, Sendable, Equatable {
    case manifestMissing                     // No manifest.json in the plugin directory
    case manifestUnreadable(String)          // Read failed or not a valid JSON object
    case missingField(String)                // Field missing or wrong type
    case invalidField(field: String, reason: String)  // Has a value but violates DevicePluginManifest constraints
}
