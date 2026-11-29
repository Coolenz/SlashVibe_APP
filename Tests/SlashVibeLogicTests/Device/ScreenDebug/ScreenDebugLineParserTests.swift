import Foundation
import Testing
@testable import SlashVibeDeviceProtocols

@Suite
struct ScreenDebugLineParserTests {
    private static let currentMicLine = "SVDBG:MIC started=1 runtime_ready=1 control_start=0 audio_start=0 input_generation=7 audio_revision=2 audio_generation=3 audio_active=1 audio_consumer=0 uac_streaming=0 buffered_samples=0 uart_rx=42 uart_bytes=588 uart_read_errors=0 uart_partial=0 uart_stack_low_water=4000 i2s_stack_low_water=3000 uart_frame_errors=36 uart_errs=1/2/3/4/5/6/7/8 control_errors=1 status_rx=8 last_uart_activity_ms=1234 sequence_gaps=3 event_overflow=4 i2s_frames=0 i2s_timeouts=0 i2s_errors=0 pool_exhaust=0 ready_overflow=0 preroll_evictions=0 consumer_conflicts=0 underflows=0 discontinuities=0"

    @Test
    func exposesOnlyBoundedHostLinkSummaryLines() {
        let status = "SVDBG:HOSTLINK STATUS status=disconnected(0) has=0 count=0 selected=255 seq=0"
        let counters = "SVDBG:HOSTLINK LINK reports=42 snapshot_ok=3 snapshot_invalid=1"
        #expect(ScreenDebugLineParser.parse(status) == .hostLinkStatus(status))
        #expect(ScreenDebugLineParser.parse(counters) == .hostLinkCounters(counters))
        let pipeline = "SVDBG:HOSTLINK PIPE snap_lock=42 snap_wait_max_ms=1 ui_apply_max_us=3100"
        #expect(ScreenDebugLineParser.parse(pipeline) == .hostLinkPipeline(pipeline))
        #expect(ScreenDebugLineParser.parse("SVDBG:HOSTLINK SELECTED title=private") == nil)
        #expect(ScreenDebugLineParser.parse(counters + String(repeating: "x", count: 512)) == nil)
    }

    @Test
    func parsesDisplayPerformanceWithoutInventingMissingCounters() {
        #expect(ScreenDebugLineParser.parse(
            "SVDBG:DISPLAY phase=running(4) anim_paused=0 page=dashboard(1) focus=2 count=5 fps_overlay=off fps=59.8 low=42.1 avg_ms=16.7 max_ms=81.2"
        ) == .perfDiagnostics(ScreenDebugPerfDiagnostics(
            page: "dashboard(1)", focus: 2, count: 5, phase: "running(4)", animationPaused: false,
            fps: 59.8, low: 42.1, averageMilliseconds: 16.7, maximumMilliseconds: 81.2,
            overlayEnabled: false
        )))
        #expect(ScreenDebugLineParser.parse("SVDBG:UI DEBUG fps=0.0") == .perfDiagnostics(
            ScreenDebugPerfDiagnostics(fps: 0)
        ))

        #expect(ScreenDebugLineParser.parse(
            "SVDBG:UI DEBUG bh=80 fps_overlay=on fps=12.3 low=1.2 avg_ms=81.3 max_ms=250.0 dirty_areas=2 dirty_px=4096 refresh_total=18446744073709551615 invalidation_total=4294967296 windows_completed=99 psram_free=1024 lvgl_running=no lvgl_runtime_us32=4294967295 lvgl_core=-1 sample_us=18446744073709551615 ui_assets=ui_assets ui_fonts=ready"
        ) == .perfDiagnostics(ScreenDebugPerfDiagnostics(
            fps: 12.3, low: 1.2, averageMilliseconds: 81.3, maximumMilliseconds: 250,
            refreshTotal: .max, invalidationTotal: 4294967296, windowsCompleted: 99,
            sampleMicroseconds: .max, lvglRunning: false, lvglRuntimeMicroseconds32: .max,
            lvglCore: -1, overlayEnabled: true
        )))
    }

    @Test(arguments: [
        "fps=nan", "fps=inf", "avg_ms=-1", "max_ms=", "fps=1 fps=2",
        "refresh_total=-1", "sample_us=18446744073709551616", "windows_completed=oops",
        "lvgl_running=maybe", "lvgl_runtime_us32=4294967296", "focus=-1", "anim_paused=maybe",
    ])
    func rejectsMalformedPerformanceFields(fields: String) {
        #expect(ScreenDebugLineParser.parse("SVDBG:UI DEBUG \(fields)") == nil)
    }

    /// The reply to `SVDBG:ID` only closes the inspection batch; identity, partition and health come from address 2.
    @Test
    func identityLineIsOnlyATerminatorAndRestartIsAcknowledged() {
        #expect(ScreenDebugLineParser.parse(
            "SVDBG:ID mode=application diag=pw_hdlc board=real_v6 app=slashvibe_dashboard version=0.3.186 elf_sha256=ab"
        ) == .deviceID)
        #expect(ScreenDebugLineParser.parse("SVDBG:ID") == nil)
        #expect(ScreenDebugLineParser.parse("SVDBG:RESTART") == .restartAcknowledged)
        #expect(ScreenDebugLineParser.parse("SVDBG:PART running=ota_1@0x20000 configured=ota_1@0x20000 next=ota_0@0x10000") == nil)
        #expect(ScreenDebugLineParser.parse("SVDBG:OTA_HEALTH state=valid pending_verify=0 monitor=1 recovered=0 notice_pending=0 last_invalid=- ota_active=0") == nil)
    }

    @Test
    func parsesResourceEvidenceWithAndWithoutKnownDigests() {
        let digest = String(repeating: "cd", count: 32)
        let assets = "SVDBG:UI_ASSETS partition=ui_assets_1 size=2048 sha256=\(digest) schema=1 pack_version=1.0.0 ready=1 verified=1 bundle=\(digest)"
        #expect(ScreenDebugLineParser.parse(assets) == .uiAssets(ScreenUIAssetObservation(
            partition: "ui_assets_1", byteCount: 2048, sha256: digest, schema: 1, packVersion: "1.0.0",
            ready: true, verified: true, bundleID: digest)))
        let empty = "SVDBG:UI_ASSETS partition=ui_assets_0 size=0 sha256=- schema=1 pack_version=- ready=0 verified=0 bundle=-"
        #expect(ScreenDebugLineParser.parse(empty) == .uiAssets(ScreenUIAssetObservation(
            partition: "ui_assets_0", byteCount: 0, sha256: nil, schema: 1, packVersion: nil,
            ready: false, verified: false, bundleID: nil)))
        let slot = "SVDBG:UI_OTA slot=ota_1 phase=app_prepared bundle=\(digest) app_sha256=\(digest) asset_sha256=\(digest) asset_size=2048"
        #expect(ScreenDebugLineParser.parse(slot) == .uiOTASlot(ScreenUIOTASlotObservation(
            slot: "ota_1", phase: "app_prepared", bundleID: digest, appSHA256: digest,
            assetSHA256: digest, assetByteCount: 2048)))
        #expect(ScreenDebugLineParser.parse(
            "SVDBG:UI_OTA slot=ota_0 phase=none bundle=- app_sha256=- asset_sha256=- asset_size=0"
        ) == .uiOTASlot(ScreenUIOTASlotObservation(
            slot: "ota_0", phase: "none", bundleID: nil, appSHA256: nil, assetSHA256: nil, assetByteCount: 0)))
        #expect(ScreenDebugLineParser.parse("SVDBG:UI_OTA slot=ota_2 phase=none bundle=- app_sha256=- asset_sha256=- asset_size=0") == nil)
        #expect(ScreenDebugLineParser.parse("SVDBG:UI_ASSETS partition=ui_assets_1 size=\(ScreenUIResourceBundleCodec.assetsMaximum + 1) sha256=- schema=1 pack_version=- ready=0 verified=0 bundle=-") == nil)
    }

    @Test
    func parsesCurrentMicDiagnosticsWithoutLegacyOTACounter() {
        #expect(ScreenDebugLineParser.parse(Self.currentMicLine) == .micDiagnostics(
            ScreenDebugMicDiagnosticsResponse(value: ScreenDebugMicDiagnostics(
                started: true,
                runtimeReady: true,
                controlStartResult: 0,
                audioStartResult: 0,
                uartRecords: 42,
                uartBytes: 588,
                uartReadErrors: 0,
                uartPartialBytes: 0,
                uartFrameErrors: 36,
                controlPayloadErrors: 1,
                statusRecords: 8,
                lastUARTActivityMilliseconds: 1234,
                sequenceGaps: 3,
                eventOverflows: 4,
                uartProtocolErrors: ScreenDebugUARTProtocolErrors(
                    cobsErrors: 1,
                    oversizeRecords: 2,
                    shortRecords: 3,
                    versionErrors: 4,
                    channelErrors: 5,
                    sequenceErrors: 6,
                    lengthErrors: 7,
                    crcErrors: 8
                )
            ))
        ))

        let mic = "SVDBG:MIC started=1 runtime_ready=1 control_start=0 audio_start=0 input_generation=7 audio_revision=2 audio_generation=3 audio_active=1 uac_streaming=0 buffered_samples=0 uart_rx=42 uart_bytes=588 uart_read_errors=0 uart_partial=0 uart_frame_errors=2 control_errors=1 status_rx=8 ota_rx=0 ota_overflow=0 last_uart_activity_ms=1234 sequence_gaps=3 event_overflow=4 i2s_frames=0 i2s_timeouts=0 i2s_errors=0 pool_exhaust=0 ready_overflow=0 underflows=0 discontinuities=0"
        #expect(ScreenDebugLineParser.parse(mic) == .micDiagnostics(
            ScreenDebugMicDiagnosticsResponse(value: ScreenDebugMicDiagnostics(
                started: true,
                runtimeReady: true,
                controlStartResult: 0,
                audioStartResult: 0,
                uartRecords: 42,
                uartBytes: 588,
                uartReadErrors: 0,
                uartPartialBytes: 0,
                uartFrameErrors: 2,
                controlPayloadErrors: 1,
                statusRecords: 8,
                otaRecords: 0,
                lastUARTActivityMilliseconds: 1234,
                sequenceGaps: 3,
                eventOverflows: 4
            ))
        ))

        let input = "SVDBG:UI INPUT ready=1 depth=0 submitted=9 consumed=9 not_ready=0 full=0 stale=0 resets=1 last_in=2 last_out=2"
        #expect(ScreenDebugLineParser.parse(input) == .inputDiagnostics(
            ScreenDebugInputDiagnosticsResponse(value: ScreenDebugInputDiagnostics(
                ready: true,
                depth: 0,
                submitted: 9,
                consumed: 9,
                rejectedNotReady: 0,
                rejectedFull: 0,
                discardedStale: 0,
                resets: 1,
                lastSubmitted: 2,
                lastConsumed: 2
            ))
        ))
    }

    @Test(arguments: [
        "", "0/0/0/0/0/0/0", "0/0/0/0/0/0/0/0/0", "/0/0/0/0/0/0/0",
        "0/0/0/0/0/0/0/", "0/0//0/0/0/0/0", "0/0/0/0/0/0/0/-1",
        "0/0/0/0/0/0/0/4294967296", "0/0/0/0/0/0/0/oops", "0/0/0/0/0/0/0/1.5",
    ])
    func rejectsMalformedUARTProtocolErrorCounters(counters: String) {
        let line = Self.currentMicLine.replacingOccurrences(
            of: "uart_errs=1/2/3/4/5/6/7/8", with: "uart_errs=\(counters)"
        )
        #expect(ScreenDebugLineParser.parse(line) == nil)
    }

    @Test(arguments: ["", "-1", "4294967296", "oops"])
    func rejectsPresentButMalformedLegacyOTACounter(counter: String) {
        #expect(ScreenDebugLineParser.parse(Self.currentMicLine + " ota_rx=\(counter)") == nil)
    }

    @Test
    func preservesFullWidthUARTProtocolErrorCounters() throws {
        let line = Self.currentMicLine.replacingOccurrences(
            of: "uart_errs=1/2/3/4/5/6/7/8", with: "uart_errs=0/0/0/0/0/0/0/4294967295"
        )
        let response = try #require(ScreenDebugLineParser.parse(line))
        guard case .micDiagnostics(let diagnostics) = response else {
            Issue.record("Expected MIC diagnostics")
            return
        }
        #expect(diagnostics.value.otaRecords == nil)
        #expect(diagnostics.value.uartProtocolErrors?.cobsErrors == 0)
        #expect(diagnostics.value.uartProtocolErrors?.crcErrors == .max)
    }

    @Test(arguments: [false, true])
    func preservesAvailableMicDiagnosticsInControlJSON(legacy: Bool) throws {
        let line = legacy
            ? Self.currentMicLine.replacingOccurrences(of: " uart_errs=1/2/3/4/5/6/7/8", with: "") + " ota_rx=0"
            : Self.currentMicLine
        let response = try #require(ScreenDebugLineParser.parse(line))
        guard case .micDiagnostics(let diagnostics) = response else {
            Issue.record("Expected MIC diagnostics")
            return
        }
        let encoded = try JSONEncoder().encode(diagnostics.value)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        if legacy {
            #expect(json["otaRecords"] as? Int == 0)
            #expect(json["uartProtocolErrors"] == nil)
        } else {
            #expect(json["otaRecords"] == nil)
            let errors = try #require(json["uartProtocolErrors"] as? [String: Any])
            #expect(errors["crcErrors"] as? Int == 8)
        }
        #expect(try JSONDecoder().decode(ScreenDebugMicDiagnostics.self, from: encoded) == diagnostics.value)
    }

    @Test
    func rejectsIncompleteDuplicateAndRetiredLines() {
        #expect(ScreenDebugLineParser.parse("SVDBG:STATUS cdc=1") == nil)
        #expect(ScreenDebugLineParser.parse("SVDBG:STATUS cdc=1 uptime_ms=1 uptime_ms=2") == nil)
        #expect(ScreenDebugLineParser.parse("SVDBG:ID app=a version=1 app=b") == nil)
        #expect(ScreenDebugLineParser.parse("SVBIN:ACK seq=4 type=0x11 arg=0 len=0") == nil)
        #expect(ScreenDebugLineParser.parse("SVUIOTA:STATUS protocol=svuiota-v1 state=verified") == nil)
        #expect(ScreenDebugLineParser.parse("SV:HELLO session=12") == nil)
    }
}
