import Foundation

/// A line of debug text emitted by the device on address 4 that the Mac consumes.
public enum ScreenDebugLine: Sendable, Equatable {
    case uiAssets(ScreenUIAssetObservation)
    case uiOTASlot(ScreenUIOTASlotObservation)
    /// The reply to `SVDBG:ID`. The device-inspection text batch ends with it; the app name, version and ELF digest are not taken from here.
    case deviceID
    case micDiagnostics(ScreenDebugMicDiagnosticsResponse)
    case deviceUptime(UInt32)
    case inputDiagnostics(ScreenDebugInputDiagnosticsResponse)
    case perfDiagnostics(ScreenDebugPerfDiagnostics)
    case hostLinkStatus(String)
    case hostLinkCounters(String)
    case hostLinkPipeline(String)
    case restartAcknowledged

    /// Maximum UI asset bundle size the Screen renderer accepts (3.5 MiB); firmware `SVDBG:UI_ASSETS` and `SVDBG:UI_OTA`.
    static let maximumAssetByteCount = 0x380000
}

public struct ScreenDebugMicDiagnosticsResponse: Sendable, Equatable {
    public let value: ScreenDebugMicDiagnostics
}

public struct ScreenDebugInputDiagnosticsResponse: Sendable, Equatable {
    public let value: ScreenDebugInputDiagnostics
}

public enum ScreenDebugLineParser {
    public static func parse(_ rawLine: String) -> ScreenDebugLine? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("SVDBG:UI_ASSETS ") || line.hasPrefix("SVDBG:UI_OTA ") {
            return parseResourceLine(line)
        }
        if line.utf8.count <= 512, line.hasPrefix("SVDBG:HOSTLINK STATUS ") {
            return .hostLinkStatus(line)
        }
        if line.utf8.count <= 512, line.hasPrefix("SVDBG:HOSTLINK LINK ") {
            return .hostLinkCounters(line)
        }
        if line.utf8.count <= 512, line.hasPrefix("SVDBG:HOSTLINK PIPE ") {
            return .hostLinkPipeline(line)
        }

        if line.hasPrefix("SVDBG:ID "), keyValueFields(in: line) != nil {
            return .deviceID
        }

        if line.hasPrefix("SVDBG:DISPLAY ") || line.hasPrefix("SVDBG:UI DEBUG ") {
            guard let fields = keyValueFields(in: line) else { return nil }
            let numericKeys = ["fps", "low", "avg_ms", "max_ms"]
            let counterKeys = ["refresh_total", "invalidation_total", "windows_completed", "sample_us"]
            guard numericKeys.allSatisfy({ fields[$0] == nil || parseNonnegativeFiniteDouble(fields[$0]) != nil }),
                  ["focus", "count"].allSatisfy({ fields[$0] == nil || parseUInt32(fields[$0]) != nil }),
                  fields["anim_paused"] == nil || parseBool(fields["anim_paused"]) != nil,
                  counterKeys.allSatisfy({ fields[$0] == nil || fields[$0].flatMap(UInt64.init) != nil }),
                  fields["lvgl_runtime_us32"] == nil || parseUInt32(fields["lvgl_runtime_us32"]) != nil,
                  fields["lvgl_core"] == nil || parseInt32(fields["lvgl_core"]) != nil,
                  fields["lvgl_running"] == nil || ["yes", "no"].contains(fields["lvgl_running"]!),
                  fields["fps_overlay"] == nil || ["on", "off"].contains(fields["fps_overlay"]!),
                  (numericKeys + counterKeys + ["lvgl_running", "lvgl_runtime_us32", "lvgl_core", "fps_overlay", "page", "focus", "count", "phase", "anim_paused"])
                    .contains(where: { fields[$0] != nil }) else { return nil }
            return .perfDiagnostics(ScreenDebugPerfDiagnostics(
                page: fields["page"],
                focus: parseUInt32(fields["focus"]),
                count: parseUInt32(fields["count"]),
                phase: fields["phase"],
                animationPaused: parseBool(fields["anim_paused"]),
                fps: parseNonnegativeFiniteDouble(fields["fps"]),
                low: parseNonnegativeFiniteDouble(fields["low"]),
                averageMilliseconds: parseNonnegativeFiniteDouble(fields["avg_ms"]),
                maximumMilliseconds: parseNonnegativeFiniteDouble(fields["max_ms"]),
                refreshTotal: fields["refresh_total"].flatMap(UInt64.init),
                invalidationTotal: fields["invalidation_total"].flatMap(UInt64.init),
                windowsCompleted: fields["windows_completed"].flatMap(UInt64.init),
                sampleMicroseconds: fields["sample_us"].flatMap(UInt64.init),
                lvglRunning: fields["lvgl_running"].map { $0 == "yes" },
                lvglRuntimeMicroseconds32: parseUInt32(fields["lvgl_runtime_us32"]),
                lvglCore: parseInt32(fields["lvgl_core"]),
                overlayEnabled: fields["fps_overlay"].map { $0 == "on" }
            ))
        }

        if line.hasPrefix("SVDBG:STATUS ") {
            guard let fields = keyValueFields(in: line),
                  let uptime = parseUInt32(fields["uptime_ms"]) else { return nil }
            return .deviceUptime(uptime)
        }

        if line.hasPrefix("SVDBG:MIC ") {
            guard let fields = keyValueFields(in: line) else { return nil }
            let otaRecords = parseUInt32(fields["ota_rx"])
            let uartProtocolErrors = parseUARTProtocolErrors(fields["uart_errs"])
            guard let started = parseBool(fields["started"]),
                  let runtimeReady = parseBool(fields["runtime_ready"]),
                  let controlStartResult = parseInt32(fields["control_start"]),
                  let audioStartResult = parseInt32(fields["audio_start"]),
                  let uartRecords = parseUInt32(fields["uart_rx"]),
                  let uartBytes = parseUInt32(fields["uart_bytes"]),
                  let uartReadErrors = parseUInt32(fields["uart_read_errors"]),
                  let uartPartialBytes = parseUInt32(fields["uart_partial"]),
                  let uartFrameErrors = parseUInt32(fields["uart_frame_errors"]),
                  let controlPayloadErrors = parseUInt32(fields["control_errors"]),
                  let statusRecords = parseUInt32(fields["status_rx"]),
                  fields["ota_rx"] == nil || otaRecords != nil,
                  fields["uart_errs"] == nil || uartProtocolErrors != nil,
                  let lastUARTActivityMilliseconds = parseUInt32(fields["last_uart_activity_ms"]),
                  let sequenceGaps = parseUInt32(fields["sequence_gaps"]),
                  let eventOverflows = parseUInt32(fields["event_overflow"]) else {
                return nil
            }
            return .micDiagnostics(ScreenDebugMicDiagnosticsResponse(value: .init(
                started: started,
                runtimeReady: runtimeReady,
                controlStartResult: controlStartResult,
                audioStartResult: audioStartResult,
                uartRecords: uartRecords,
                uartBytes: uartBytes,
                uartReadErrors: uartReadErrors,
                uartPartialBytes: uartPartialBytes,
                uartFrameErrors: uartFrameErrors,
                controlPayloadErrors: controlPayloadErrors,
                statusRecords: statusRecords,
                otaRecords: otaRecords,
                lastUARTActivityMilliseconds: lastUARTActivityMilliseconds,
                sequenceGaps: sequenceGaps,
                eventOverflows: eventOverflows,
                uartProtocolErrors: uartProtocolErrors
            )))
        }

        if line.hasPrefix("SVDBG:UI INPUT ") {
            guard let fields = keyValueFields(in: line),
                  let ready = parseBool(fields["ready"]),
                  let depth = parseUInt32(fields["depth"]),
                  let submitted = parseUInt32(fields["submitted"]),
                  let consumed = parseUInt32(fields["consumed"]),
                  let rejectedNotReady = parseUInt32(fields["not_ready"]),
                  let rejectedFull = parseUInt32(fields["full"]),
                  let discardedStale = parseUInt32(fields["stale"]),
                  let resets = parseUInt32(fields["resets"]),
                  let lastSubmitted = parseUInt32(fields["last_in"]),
                  let lastConsumed = parseUInt32(fields["last_out"]) else {
                return nil
            }
            return .inputDiagnostics(ScreenDebugInputDiagnosticsResponse(value: .init(
                ready: ready,
                depth: depth,
                submitted: submitted,
                consumed: consumed,
                rejectedNotReady: rejectedNotReady,
                rejectedFull: rejectedFull,
                discardedStale: discardedStale,
                resets: resets,
                lastSubmitted: lastSubmitted,
                lastConsumed: lastConsumed
            )))
        }

        if line == "SVDBG:RESTART" {
            return .restartAcknowledged
        }

        return nil
    }

    /// Fields in `key=value` form; a key appearing twice is treated as unparseable.
    public static func keyValueFields(in line: String) -> [String: String]? {
        var result: [String: String] = [:]
        for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            guard let separator = token.firstIndex(of: "=") else { continue }
            let key = String(token[..<separator])
            let valueStart = token.index(after: separator)
            guard result[key] == nil else { return nil }
            result[key] = String(token.suffix(from: valueStart))
        }
        return result
    }

    /// SHA-256 of 64 lowercase hex characters; other forms return nil.
    public static func validDigest(_ value: String?) -> String? {
        guard let value, value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return value
    }

    /// Resource evidence in the `SVDBG:STATUS OTA` reply.
    static func parseResourceLine(_ line: String) -> ScreenDebugLine? {
        guard line.utf8.count <= 1024, let fields = keyValueFields(in: line) else { return nil }
        if line.hasPrefix("SVDBG:UI_ASSETS ") {
            guard let partition = fields["partition"], ["ui_assets_0", "ui_assets_1"].contains(partition),
                  let count = number(fields["size"]), count <= ScreenDebugLine.maximumAssetByteCount,
                  let schema = number(fields["schema"]), let ready = bit(fields["ready"]),
                  let verified = bit(fields["verified"]),
                  fields["sha256"] == "-" || validDigest(fields["sha256"]) != nil,
                  fields["bundle"] == "-" || validDigest(fields["bundle"]) != nil,
                  let version = fields["pack_version"], (1...15).contains(version.utf8.count),
                  version.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { return nil }
            return .uiAssets(.init(partition: partition, byteCount: count, sha256: validDigest(fields["sha256"]),
                schema: schema, packVersion: version == "-" ? nil : version, ready: ready, verified: verified,
                bundleID: validDigest(fields["bundle"])))
        }
        if line.hasPrefix("SVDBG:UI_OTA ") {
            guard let slot = fields["slot"], ["ota_0", "ota_1"].contains(slot),
                  let phase = fields["phase"],
                  ["none", "corrupt", "staging", "assets_verified", "app_prepared", "aborted"].contains(phase),
                  let size = number(fields["asset_size"]), size <= ScreenDebugLine.maximumAssetByteCount,
                  ["bundle", "app_sha256", "asset_sha256"].allSatisfy({ fields[$0] == "-" || validDigest(fields[$0]) != nil }) else { return nil }
            return .uiOTASlot(.init(slot: slot, phase: phase, bundleID: validDigest(fields["bundle"]),
                appSHA256: validDigest(fields["app_sha256"]), assetSHA256: validDigest(fields["asset_sha256"]),
                assetByteCount: size))
        }
        return nil
    }

    private static func number(_ value: String?) -> Int? {
        guard let value, let number = UInt32(value) else { return nil }
        return Int(number)
    }

    private static func bit(_ value: String?) -> Bool? {
        if value == "0" { return false }
        if value == "1" { return true }
        return nil
    }

    private static func parseBool(_ value: String?) -> Bool? {
        switch value {
        case "1", "true": true
        case "0", "false": false
        default: nil
        }
    }

    private static func parseUARTProtocolErrors(_ value: String?) -> ScreenDebugUARTProtocolErrors? {
        guard let value else { return nil }
        let fields = value.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 8 else { return nil }
        let counters = fields.compactMap { UInt32($0) }
        guard counters.count == 8 else { return nil }
        return ScreenDebugUARTProtocolErrors(
            cobsErrors: counters[0],
            oversizeRecords: counters[1],
            shortRecords: counters[2],
            versionErrors: counters[3],
            channelErrors: counters[4],
            sequenceErrors: counters[5],
            lengthErrors: counters[6],
            crcErrors: counters[7]
        )
    }

    private static func parseUInt32(_ value: String?) -> UInt32? {
        guard let value else { return nil }
        if value.lowercased().hasPrefix("0x") {
            return UInt32(value.dropFirst(2), radix: 16)
        }
        return UInt32(value)
    }

    private static func parseNonnegativeFiniteDouble(_ value: String?) -> Double? {
        guard let value, let parsed = Double(value), parsed.isFinite, parsed >= 0 else { return nil }
        return parsed
    }

    private static func parseInt32(_ value: String?) -> Int32? {
        guard let value else { return nil }
        return Int32(value)
    }
}
