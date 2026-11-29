import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore

/// A control message request the host wrote to address 2, for tests to assert request id and method.
struct CDCControlRequest: Decodable, Equatable {
    let id: UInt32
    let target: String
    let method: String
    let args: PluginLinkJSON
}

enum CDCConnectionDoubleError: Error {
    case writeFailed
    case conditionNotMet
}

/// Device-side faults a test can inject.
enum CDCConnectionDoubleAction: Sendable {
    case silentControlQueries
    case failingControlQueries(String)
    case malformedFirmwareIdentity

    func apply(to connection: CDCConnectionDouble) {
        switch self {
        case .silentControlQueries: connection.stopAnsweringControlQueries()
        case .failingControlQueries(let code): connection.failControlQueries(with: code)
        case .malformedFirmwareIdentity: connection.setIdentity { $0.elfSHA256 = "not-a-digest" }
        }
    }
}

/// pw_hdlc serial stand-in: records every frame the host writes; device-side frames are fed in by the test, and the handshake and snapshot results are answered automatically by script.
final class CDCConnectionDouble: CDCConnection, @unchecked Sendable {
    struct Identity {
        var mode = "application"
        var board = "real_v6_boe_3_97_no_small"
        var firmwareVersion = "0.3.186"
        var applicationName = "slashvibe_dashboard"
        var elfSHA256 = String(repeating: "ab", count: 32)
        var taskCapacity: UInt8 = 16
        /// Partitions and health reported by `maint.ota.inspect`.
        var runningPartition = "ota_1"
        var configuredPartition = "ota_1"
        var health = "valid"
        var pendingVerify = false
        var recovered = false
        var lastInvalidPartition: String? = nil
        /// Session IDs of the next this-many binding echoes that are wrong, simulating late or crossed identity replies.
        var wrongSessionEchoes = 0
    }

    /// Resource evidence reported by `SVDBG:STATUS OTA`.
    static let bundleDigest = String(repeating: "cd", count: 32)
    static let appDigest = String(repeating: "12", count: 32)
    static let assetDigest = String(repeating: "ef", count: 32)

    let bytes: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let openError: (any Error)?
    private let beforeOpen: (@Sendable () async -> Void)?
    private let lock = NSLock()
    private let suspendedWrite = CDCSuspendedWrite()
    private var decoder = USBHDLCFrameDecoder()
    private var frames: [USBHDLCFrame] = []
    private var opens = 0
    private var closes = 0
    private var shouldSuspendNextWrite = false
    private var identity = Identity()
    private var answersHello = true
    private var withheldHelloReplies = 0
    private var answersDebugCommands = true
    private var answersControlQueries = true
    private var controlQueryError: String?
    private var advertisedMethods: [(target: String, method: String)] = []
    /// The ok member of `TX/status.battery.read`; when nil, the device stays silent on reads.
    private var txBatteryFields: String?
    private var txBatteryError: String?
    /// The simulated device's display mode. When non-nil, `sys.protocol.list` advertises the two display mode methods,
    /// `display.mode.read` returns it, and `display.mode.set` changes it and acknowledges.
    private var displayMode: USBDisplayMode?
    /// `display.mode.set` keeps ending with this error code, and the device mode does not change.
    private var displayModeSetError: String?
    /// When true, the device does not answer `display.mode.read`.
    private var displayModeReadsSilent = false
    private var settingsRevision: UInt32 = 3
    private var settingsApplyFailure: (code: String, revision: UInt32?)?
    private var answersSoundAssets = true
    private var soundAssetFailureCode: Int32?
    private var withheldSnapshotReplies = 0
    /// A half-received snapshot: total length, chunk count and the chunks that have arrived.
    private var snapshotFragments: [UInt64: (total: Int, count: Int, chunks: [Int: Data])] = [:]

    init(openError: (any Error)? = nil, beforeOpen: (@Sendable () async -> Void)? = nil) {
        self.openError = openError
        self.beforeOpen = beforeOpen
        (bytes, continuation) = AsyncStream.makeStream()
    }

    var openCount: Int { lock.withLock { opens } }
    var closeCount: Int { lock.withLock { closes } }
    var writtenFrames: [USBHDLCFrame] { lock.withLock { frames } }

    func bodies(at address: USBHDLCAddress) -> [Data] {
        writtenFrames.filter { $0.address == address }.map(\.body)
    }

    func controlRequests() -> [CDCControlRequest] {
        bodies(at: .controlMessage).compactMap {
            try? JSONDecoder().decode(CDCControlRequest.self, from: $0)
        }
    }

    func setIdentity(_ update: (inout Identity) -> Void) {
        lock.withLock { update(&identity) }
    }

    func stopAnsweringHello() {
        lock.withLock { answersHello = false }
    }

    /// The next `count` hello requests are not answered, simulating the device's control messages not being ready yet.
    func withholdHelloReplies(_ count: Int) {
        lock.withLock { withheldHelloReplies = count }
    }

    /// Stop auto-answering debug commands at address 4; the test supplies the reply itself.
    func stopAnsweringDebugCommands() {
        lock.withLock { answersDebugCommands = false }
    }

    /// Stop auto-answering the two firmware queries (`maint.ota.inspect`, `diag.firmware.read`), simulating a device that is silent on them.
    func stopAnsweringControlQueries() {
        lock.withLock { answersControlQueries = false }
    }

    /// Both firmware queries always end with this error code, simulating the device replying with an error.
    func failControlQueries(with code: String) {
        lock.withLock { controlQueryError = code }
    }

    /// Methods that `sys.protocol.list` keeps advertising besides hello.
    func advertiseControlMethods(_ methods: [(target: String, method: String)]) {
        lock.withLock { advertisedMethods = methods }
    }

    /// The next `TX/status.battery.read` replies with this ok member.
    func answerTXBattery(_ fields: String) {
        lock.withLock { txBatteryFields = fields }
    }

    /// The next `TX/status.battery.read` ends with this error code.
    func failTXBattery(with code: String) {
        lock.withLock { txBatteryError = code }
    }

    /// Make the simulated device carry display mode methods, with start mode `mode`.
    func simulateDisplayMode(_ mode: USBDisplayMode) {
        lock.withLock { displayMode = mode }
    }

    /// `display.mode.set` keeps ending with this error code until the next successful path is taken.
    func failDisplayModeSets(with code: String) {
        lock.withLock { displayModeSetError = code }
    }

    /// Stop answering `display.mode.read`; the simulated device is silent on reads.
    func silenceDisplayModeReads() {
        lock.withLock { displayModeReadsSilent = true }
    }

    var simulatedDisplayMode: USBDisplayMode? {
        lock.withLock { displayMode }
    }

    /// Authoritative revision number reported by settings reads and writes.
    func setSettingsRevision(_ revision: UInt32) {
        lock.withLock { settingsRevision = revision }
    }

    /// The next settings write ends with error; `conflict` may carry the current revision.
    func failNextSettingsApply(code: String, revision: UInt32? = nil) {
        lock.withLock { settingsApplyFailure = (code, revision) }
    }

    /// Stop finishing sound-effect transactions; the test decides when to disconnect or wait for the timeout.
    func stopAnsweringSoundAssets() {
        lock.withLock { answersSoundAssets = false }
    }

    /// The next sound-effect transaction ends with this device error code; a failure in BEGIN/DATA returns the terminal state early.
    func failNextSoundAsset(errorCode: Int32) {
        lock.withLock { soundAssetFailureCode = errorCode }
    }

    /// The next `count` fully received snapshots get no result, simulating the result being lost in transit.
    func withholdSnapshotReplies(_ count: Int) {
        lock.withLock { withheldSnapshotReplies = count }
    }

    /// The next write is suspended until `resumeSuspendedWrite()`, holding this write in transit.
    func suspendNextWrite() {
        lock.withLock { shouldSuspendNextWrite = true }
    }

    func waitUntilWriteIsSuspended() async throws {
        try await suspendedWrite.waitUntilSuspended()
    }

    func resumeSuspendedWrite() async {
        await suspendedWrite.resume()
    }

    /// Every attempt is counted, including attempts where opening failed.
    func open() async throws {
        lock.withLock { opens += 1 }
        if let beforeOpen { await beforeOpen() }
        if let openError { throw openError }
    }

    func close() async {
        lock.withLock { closes += 1 }
    }

    func write(_ data: Data) async throws {
        let outcome = lock.withLock { () -> (suspended: Bool, replies: [USBHDLCFrame]) in
            let suspended = shouldSuspendNextWrite
            shouldSuspendNextWrite = false
            let received = decoder.append(data)
            frames.append(contentsOf: received)
            return (suspended, received.flatMap(autoAnswer))
        }
        if outcome.suspended { try await suspendedWrite.suspend() }
        for reply in outcome.replies { emit(USBHDLCFrameCodec.encode(reply)) }
    }

    /// Feed in one frame sent by the device. When `chunks` is greater than 1, the on-wire bytes are split into that many segments and sent in batches, simulating serial packet splitting.
    func send(_ address: USBHDLCAddress, _ body: Data, chunks: Int = 1) {
        let wire = USBHDLCFrameCodec.encode(USBHDLCFrame(address: address, body: body))
        let chunkSize = max(1, (wire.count + chunks - 1) / chunks)
        var start = 0
        while start < wire.count {
            let end = min(wire.count, start + chunkSize)
            emit(Data(wire[start..<end]))
            start = end
        }
    }

    func emit(_ data: Data) {
        continuation.yield(data)
    }

    func finish() {
        continuation.finish()
    }

    /// Polls until the written frames satisfy the condition; on timeout records a failure and throws.
    func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @Sendable ([USBHDLCFrame]) -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition(writtenFrames) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("the transport did not write the expected frame before the timeout")
        throw CDCConnectionDoubleError.conditionNotMet
    }

    /// Called under the lock: answers hello, list, the device business session binding and debug queries per script, returning the frames the device sends back to the host.
    private func autoAnswer(for frame: USBHDLCFrame) -> [USBHDLCFrame] {
        switch frame.address {
        case .controlMessage:
            guard let request = try? JSONDecoder().decode(CDCControlRequest.self, from: frame.body) else {
                return []
            }
            switch request.method {
            case USBControlMethod.hello.name:
                guard answersHello else { return [] }
                guard withheldHelloReplies == 0 else {
                    withheldHelloReplies -= 1
                    return []
                }
                let fields = #"{"mode":"\#(identity.mode)","board":"\#(identity.board)","fw":"\#(identity.firmwareVersion)","max_line":1024,"max_reads":1,"max_actions":1}"#
                return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
            case USBControlMethod.list.name:
                let displayMethods = displayMode == nil ? [] : [
                    ("ESP32P4", USBDisplayModeControl.read.name),
                    ("ESP32P4", USBDisplayModeControl.set.name),
                ]
                let items = [("ESP32P4", USBControlMethod.hello.name)] + advertisedMethods + displayMethods
                let encoded = items.map {
                    #"{"target":"\#($0.0)","method":"\#($0.1)"}"#
                }.joined(separator: ",")
                let fields = #"{"items":[\#(encoded)]}"#
                return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
            case USBScreenSettingsControl.read.name:
                let fields = Self.settingsFields(revision: settingsRevision)
                return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
            case USBScreenSettingsControl.apply.name:
                if let failure = settingsApplyFailure {
                    settingsApplyFailure = nil
                    let body = Self.error(
                        request,
                        code: failure.code,
                        retryable: false,
                        revision: failure.revision
                    )
                    return [USBHDLCFrame(address: .controlMessage, body: body)]
                }
                let fields = Self.settingsFields(revision: settingsRevision)
                return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
            case USBControlMethod.otaInspect.name, USBControlMethod.firmwareRead.name:
                guard answersControlQueries else { return [] }
                if let code = controlQueryError {
                    let failure = #"{"code":"\#(code)","retryable":false}"#
                    return [USBHDLCFrame(address: .controlMessage, body: Self.envelope(request, "error", failure))]
                }
                if request.method == USBControlMethod.otaInspect.name {
                    let fields = #"{"version":"\#(identity.firmwareVersion)","running":"\#(identity.runningPartition)","configured":"\#(identity.configuredPartition)","health":"\#(identity.health)","pending_verify":\#(identity.pendingVerify),"app":"\#(identity.applicationName)","recovered":\#(identity.recovered),"last_invalid":"\#(identity.lastInvalidPartition ?? "-")"}"#
                    return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
                }
                let fields = #"{"version":"\#(identity.firmwareVersion)","idf":"v5.5.1","sha256":"\#(identity.elfSHA256)"}"#
                return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
            case USBTXBatteryControl.read.name:
                if let code = txBatteryError {
                    txBatteryError = nil
                    let failure = #"{"code":"\#(code)","retryable":false}"#
                    return [USBHDLCFrame(address: .controlMessage, body: Self.envelope(request, "error", failure))]
                }
                guard request.target == "TX", let fields = txBatteryFields else { return [] }
                return [USBHDLCFrame(address: .controlMessage, body: Self.ok(request, fields))]
            case USBDisplayModeControl.read.name:
                guard let displayMode, !displayModeReadsSilent else { return [] }
                return [USBHDLCFrame(
                    address: .controlMessage, body: Self.ok(request, #"{"mode":"\#(displayMode.rawValue)"}"#))]
            case USBDisplayModeControl.set.name:
                guard displayMode != nil else { return [] }
                let failure: String
                if let code = displayModeSetError {
                    failure = #"{"code":"\#(code)","retryable":true}"#
                } else if case .object(let args) = request.args, case .string(let name)? = args["mode"],
                          let mode = USBDisplayMode(rawValue: name) {
                    displayMode = mode
                    return [USBHDLCFrame(
                        address: .controlMessage, body: Self.ok(request, #"{"mode":"\#(mode.rawValue)"}"#))]
                } else {
                    failure = #"{"code":"invalid_argument","retryable":false}"#
                }
                return [USBHDLCFrame(address: .controlMessage, body: Self.envelope(request, "error", failure))]
            default:
                return []
            }
        case .deviceBusiness where frame.body.first == USBDeviceSession.bindType:
            guard frame.body.count == 9 else { return [] }
            var echoedSession = frame.body.dropFirst()
            if identity.wrongSessionEchoes > 0 {
                identity.wrongSessionEchoes -= 1
                var wrong = UInt64(0)
                for byte in echoedSession.reversed() { wrong = wrong << 8 | UInt64(byte) }
                echoedSession = withUnsafeBytes(of: (wrong &+ 1).littleEndian) { Data($0) }
            }
            var identityReply = Data([USBDeviceSession.identityType])
            identityReply.append(echoedSession)
            identityReply.append(USBDeviceSession.screenRole)
            identityReply.append(identity.taskCapacity)
            return [USBHDLCFrame(address: .deviceBusiness, body: identityReply)]
        case .deviceBusiness where Self.isSoundAssetFrame(frame.body):
            guard answersSoundAssets,
                  let reply = soundAssetReplyLocked(for: frame.body) else { return [] }
            return [reply]
        case .deviceBusiness where frame.body.first == USBDeviceBusinessType.snapshotFragment.rawValue:
            guard let reply = snapshotResult(for: frame.body) else { return [] }
            return [reply]
        case .debug:
            guard answersDebugCommands,
                  let command = String(data: frame.body, encoding: .utf8) else { return [] }
            switch command {
            case "SVDBG:ID":
                return [Self.debugLine(
                    "SVDBG:ID mode=\(identity.mode) diag=pw_hdlc board=\(identity.board) usb=303a:40a2 app=\(identity.applicationName) version=\(identity.firmwareVersion) elf_sha256=\(identity.elfSHA256) built=  selected_app=\(identity.applicationName)")]
            case "SVDBG:STATUS":
                return [Self.debugLine("SVDBG:STATUS cdc=1 uptime_ms=123456")]
            // V6 replies to this query with five lines: two lines of resource evidence plus partitions and health -- evidence for those two comes from control messages.
            case "SVDBG:STATUS OTA":
                return [
                    Self.debugLine("SVDBG:UI_ASSETS partition=ui_assets_1 size=2048 sha256=\(Self.assetDigest) schema=1 pack_version=1.0.0 ready=1 verified=1 bundle=\(Self.bundleDigest)"),
                    Self.debugLine("SVDBG:UI_OTA slot=ota_0 phase=none bundle=- app_sha256=- asset_sha256=- asset_size=0"),
                    Self.debugLine("SVDBG:UI_OTA slot=ota_1 phase=assets_verified bundle=\(Self.bundleDigest) app_sha256=\(Self.appDigest) asset_sha256=\(Self.assetDigest) asset_size=2048"),
                    Self.debugLine("SVDBG:OTA_HEALTH state=valid pending_verify=0 monitor=1 recovered=0 notice_pending=0 last_invalid=- ota_active=0"),
                    Self.debugLine("SVDBG:PART running=ota_1@0x20000 configured=ota_1@0x20000 next=ota_0@0x10000"),
                ]
            case "SVDBG:RESTART":
                return [frame]
            default:
                return []
            }
        default:
            return []
        }
    }

    private static func isSoundAssetFrame(_ body: Data) -> Bool {
        guard let type = body.first else { return false }
        return (0x34...0x37).contains(type)
    }

    /// Called under the lock: silent on BEGIN/DATA success, replies with a terminal state on END/CLEAR; when a fault is configured, replies with an error early on the next frame.
    private func soundAssetReplyLocked(for body: Data) -> USBHDLCFrame? {
        guard body.count >= 6,
              let type = body.first,
              let slot = ScreenSoundSlot(rawValue: body[1]),
              let requestID = USBBinaryCodec.readUInt32(body, offset: 2) else { return nil }
        let code: Int32
        switch type {
        case 0x34, 0x35:
            guard let failure = soundAssetFailureCode else { return nil }
            soundAssetFailureCode = nil
            code = failure
        case 0x36, 0x37:
            code = soundAssetFailureCode ?? 0
            soundAssetFailureCode = nil
        default:
            return nil
        }
        var result = Data([USBDeviceBusinessType.soundAssetResult.rawValue, slot.rawValue])
        result.append(USBBinaryCodec.uint32(requestID))
        result.append(USBBinaryCodec.uint32(UInt32(bitPattern: code)))
        return USBHDLCFrame(address: .deviceBusiness, body: result)
    }

    /// Called under the lock: replies with a result after collecting all snapshot chunks. A whole-snapshot CRC mismatch or length mismatch is rejected as illegal data.
    private func snapshotResult(for body: Data) -> USBHDLCFrame? {
        let headerLength = 1 + USBSnapshotFragmenter.headerLength
        guard body.count >= headerLength,
              let number = USBBinaryCodec.readUInt64(body, offset: 1),
              let index = USBBinaryCodec.readUInt16(body, offset: 9),
              let count = USBBinaryCodec.readUInt16(body, offset: 11),
              let total = USBBinaryCodec.readUInt32(body, offset: 13) else { return nil }
        var received = snapshotFragments[number] ?? (Int(total), Int(count), [:])
        received.chunks[Int(index)] = Data(body.dropFirst(headerLength))
        guard received.chunks.count >= received.count else {
            snapshotFragments[number] = received
            return nil
        }
        snapshotFragments[number] = nil
        guard withheldSnapshotReplies == 0 else {
            withheldSnapshotReplies -= 1
            return nil
        }
        let transaction = (0..<received.count).compactMap { received.chunks[$0] }.reduce(into: Data()) { $0.append($1) }
        let digestMatches = transaction.count == received.total && transaction.count >= USBSnapshotTransaction.headerLength + 4
            && USBBinaryCodec.readUInt32(transaction, offset: transaction.count - 4)
                == CRC32.checksum(transaction.dropLast(4))
        let rejection: UInt8? = digestMatches ? nil : USBSnapshotRejectReason.invalidPayload
        let committed = rejection == nil
        var reply = Data([committed
            ? USBDeviceBusinessType.snapshotCommitted.rawValue
            : USBDeviceBusinessType.snapshotRejected.rawValue])
        reply.append(USBBinaryCodec.uint64(number))
        if let rejection {
            reply.append(rejection)
        } else {
            // Echo the target version and result summary from the transaction header, with the duplicate flag 0.
            let targetVersion = transaction.index(transaction.startIndex, offsetBy: 14)
            reply.append(transaction[targetVersion..<transaction.index(targetVersion, offsetBy: 8)])
            reply.append(0)
        }
        return USBHDLCFrame(address: .deviceBusiness, body: reply)
    }

    private static func debugLine(_ line: String) -> USBHDLCFrame {
        USBHDLCFrame(address: .debug, body: Data(line.utf8))
    }

    private static func ok(_ request: CDCControlRequest, _ fields: String) -> Data {
        envelope(request, "ok", fields)
    }

    private static func error(
        _ request: CDCControlRequest,
        code: String,
        retryable: Bool,
        revision: UInt32?
    ) -> Data {
        let revisionField = revision.map { #","revision":\#($0)"# } ?? ""
        return envelope(
            request,
            "error",
            #"{"code":"\#(code)","retryable":\#(retryable)\#(revisionField)}"#
        )
    }

    private static func settingsFields(revision: UInt32) -> String {
        #"{"revision":\#(revision),"values":{"brightness_percent":60,"joystick_transform":3,"sound_effects":true,"startup_sound_enabled":false,"startup_preset":1},"persistence":"stored"}"#
    }

    private static func envelope(_ request: CDCControlRequest, _ kind: String, _ value: String) -> Data {
        Data(#"{"id":\#(request.id),"target":"\#(request.target)","method":"\#(request.method)","\#(kind)":\#(value)}"#.utf8)
    }
}

/// Suspended-write probe: `suspend()` blocks until `resume()`. Waits are always bounded and fail fast on contract mismatch, so the test process never hangs indefinitely.
private actor CDCSuspendedWrite {
    private var suspendRequested = false
    private var resumed = false

    func suspend(timeout: Duration = .seconds(10)) async throws {
        suspendRequested = true
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline && !resumed {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func waitUntilSuspended(timeout: Duration = .seconds(10)) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline && !suspendRequested {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard suspendRequested else { throw CDCConnectionDoubleError.conditionNotMet }
    }

    func resume() {
        resumed = true
    }
}
