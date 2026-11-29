import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Display data of the failure page: one user-facing conclusion, plus a set of developer-facing facts.
/// The facts come from snapshots and device observations, and the error itself keeps the case name and associated values of `String(reflecting:)`.
struct FirmwareFailureDiagnostics: Equatable {
    enum Kind: Equatable {
        /// The device explicitly rejected the write.
        case rejected
        /// The connection was interrupted during transfer, or the device could not be read.
        case disconnected
        /// Other failures that did not take effect.
        case incomplete

        var allowsRetry: Bool { self != .rejected }
    }

    struct Field: Equatable {
        let key: String
        let value: String
    }

    let kind: Kind
    let fields: [Field]

    var copyText: String {
        fields.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
    }
}

enum FirmwareFailureDiagnosticsBuilder {
    static func make(
        workflow: DeviceFirmwareWorkflowSnapshot,
        appVersion: String,
        channel: String,
        macOSVersion: String,
        now: Date = Date()
    ) -> FirmwareFailureDiagnostics? {
        let screenFailure = workflow.currentUpdate?.screen?.failure
        let failure = workflow.currentUpdate?.failure ?? screenFailure ?? workflow.failure
        guard let failure else { return nil }

        let diagnostics = unique([
            screenFailure?.diagnostic,
            workflow.currentUpdate?.failure?.diagnostic,
            workflow.failure?.diagnostic
        ])
        let kind = classify(diagnostics: diagnostics)

        var fields: [FirmwareFailureDiagnostics.Field] = [
            FirmwareFailureDiagnostics.Field(key: "stage", value: stage(workflow)),
            FirmwareFailureDiagnostics.Field(key: "error", value: diagnostics.first ?? failure.description)
        ]
        if diagnostics.count > 1 {
            fields.append(FirmwareFailureDiagnostics.Field(key: "cause", value: diagnostics[1]))
        }
        if let device = deviceLine(in: diagnostics) {
            fields.append(FirmwareFailureDiagnostics.Field(key: "device", value: device))
        }
        if let operationID = workflow.currentUpdate?.operationID ?? workflow.operationID {
            fields.append(FirmwareFailureDiagnostics.Field(key: "operation", value: operationID.uuidString))
        }
        if let target = targetLine(workflow.currentUpdate) {
            fields.append(FirmwareFailureDiagnostics.Field(key: "target", value: target))
        }
        if let running = runningLine(workflow.currentUpdate) {
            fields.append(FirmwareFailureDiagnostics.Field(key: "running", value: running))
        }
        fields.append(FirmwareFailureDiagnostics.Field(
            key: "app",
            value: "v\(appVersion) (\(channel)) · \(macOSVersion) · \(timestamp(now))"
        ))
        return FirmwareFailureDiagnostics(kind: kind, fields: fields)
    }

    static func classify(
        diagnostics: [String]
    ) -> FirmwareFailureDiagnostics.Kind {
        if diagnostics.contains(where: { $0.contains("deviceRejected") }) { return .rejected }
        if diagnostics.contains(where: {
            $0.contains("disconnected") || $0.contains("responseStreamEnded")
                || $0.contains("deviceNotReady") || $0.contains("bindingChanged")
                || $0.contains("maintenanceActive")
        }) {
            return .disconnected
        }
        return .incomplete
    }

    private static func stage(_ workflow: DeviceFirmwareWorkflowSnapshot) -> String {
        let target = workflow.currentTarget?.rawValue ?? workflow.currentUpdate?.target.rawValue ?? "none"
        let updatePhase = workflow.currentUpdate?.phase.rawValue ?? "none"
        return "\(target) · workflow=\(workflow.phase.rawValue) · device=\(updatePhase)"
    }

    private static func targetLine(_ update: DeviceFirmwareUpdateSnapshot?) -> String? {
        guard let update, let image = update.image else { return nil }
        var parts: [String] = []
        if let partition = update.screen?.targetPartition {
            parts.append(partition)
        }
        parts.append("\(image.productID) \(image.version)")
        if let revision = image.revision {
            parts.append("rev \(revision)")
        }
        parts.append("sha256 \(image.sha256.prefix(8))…")
        parts.append("\(image.byteCount) B")
        return parts.joined(separator: " · ")
    }

    private static func runningLine(_ update: DeviceFirmwareUpdateSnapshot?) -> String? {
        guard let update else { return nil }
        if let observation = update.inspection?.observation {
            var parts = [
                observation.runningPartition,
                "\(observation.applicationName ?? "unknown") \(observation.version ?? "unknown version")"
            ]
            if let health = observation.health {
                parts.append("health \(health.state)")
                parts.append("pending_verify=\(health.pendingVerify ? 1 : 0)")
                parts.append("recovered=\(health.recovered ? 1 : 0)")
                if let invalid = health.lastInvalidPartition {
                    parts.append("last_invalid=\(invalid)")
                }
            } else {
                parts.append("health unknown")
            }
            if observation.configuredPartition != observation.runningPartition {
                parts.append("configured=\(observation.configuredPartition)")
            }
            return parts.joined(separator: " · ")
        }
        if let observation = update.observation {
            return [
                "state=\(observation.state)",
                "detail=\(observation.detail)",
                "revision=\(observation.revision)",
                "next_offset=\(observation.nextOffset)"
            ].joined(separator: " · ")
        }
        return nil
    }

    /// The device's raw error is hidden in the associated value of `deviceRejected("…")`, and is pulled out into its own row.
    private static func deviceLine(in diagnostics: [String]) -> String? {
        for diagnostic in diagnostics {
            guard let marker = diagnostic.range(of: "deviceRejected(") else { continue }
            let payload = diagnostic[marker.upperBound...]
                .trimmingCharacters(in: CharacterSet(charactersIn: "\")"))
            if !payload.isEmpty { return payload }
        }
        return nil
    }

    private static func unique(_ values: [String?]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for value in values {
            guard let value, !value.isEmpty, seen.insert(value).inserted else { continue }
            result.append(value)
        }
        return result
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// Host environment facts in the diagnostic information, read directly from the build-injected Info.plist.
enum FirmwareDiagnosticsHost {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    static var channel: String {
        Bundle.main.object(forInfoDictionaryKey: "SlashVibeUpdateChannel") as? String ?? "unknown"
    }

    static var macOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion)"
    }
}
