import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI
import SlashVibeDeviceProtocols

/// The real firmware UI of the device screen: the same rendering library `libSlashVibeFirmwareScreen.dylib` as the exploration version's simulated device
/// (compiled from the screen firmware repository, packaging see `Scripts/firmware-screen/build_firmware_screen.sh`); give it a dashboard and take the 800 × 480 picture.
/// The renderer is an in-process singleton and serves only one screen at a time: while the simulated device window is showing it belongs to the simulated device
/// (`DeviceWindowPresence.ownsRenderer`), and the Settings page preview does not touch it; the library is initialized only once.
/// Only `build_app.sh --firmware-screen` packs this library into the bundle; Xcode Run, DMG, and CI builds do not have it, and `shared` is nil then:
/// the Settings page does not show the ordering preview, the simulated device window shows "Preview unavailable", and the other settings work as usual.
/// The environment variable `SLASHVIBE_FIRMWARE_SCREEN_LIBRARY` names a library outside the bundle, by absolute path: the test host has no bundle to
/// carry one, so the test runners hand it the library built by `Scripts/firmware-screen/build_firmware_screen.sh`.
@MainActor
final class DeviceFirmwareRenderer {
    static let shared: DeviceFirmwareRenderer? = DeviceFirmwareRenderer()
    static let width = 800
    static let height = 480
    nonisolated static let libraryEnvironmentKey = "SLASHVIBE_FIRMWARE_SCREEN_LIBRARY"

    /// The library this process loads: the path the environment names, else the app bundle's Frameworks directory.
    /// Read before the first load, so the variable must be set when the process starts.
    nonisolated static var libraryURL: URL? {
        if let path = ProcessInfo.processInfo.environment[libraryEnvironmentKey], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return bundledLibraryURL
    }

    /// Whether there is a library to load: the environment names one, or the app bundle carries one. The bundle's place exists in
    /// every build; only `build_app.sh --firmware-screen` puts the library there.
    nonisolated static var libraryIsReachable: Bool {
        ProcessInfo.processInfo.environment[libraryEnvironmentKey]?.isEmpty == false
            || bundledLibraryURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }

    nonisolated private static var bundledLibraryURL: URL? {
        Bundle.main.privateFrameworksURL?.appendingPathComponent("libSlashVibeFirmwareScreen.dylib")
    }

    let startedAt = ProcessInfo.processInfo.systemUptime
    private let frame: @convention(c) (UInt32) -> UnsafeRawPointer?
    private let submit: @convention(c) (UnsafePointer<CChar>) -> Int32
    private let keyPress: @convention(c) (UInt32) -> Void
    private let holdDirection: @convention(c) (Int32) -> Void
    private let intent: @convention(c) () -> UnsafePointer<CChar>?
    private let focusFunction: @convention(c) () -> UInt64
    private let detailFunction: @convention(c) () -> Int32
    private let selectFunction: @convention(c) (UInt64, Int32) -> Void
    private let taskState: @convention(c) (UnsafePointer<UInt8>?, UInt32, UInt64) -> Int32
    private let beginMirrorSessionFunction: @convention(c) () -> Void
    private let resetMirrorFunction: @convention(c) () -> Void
    /// The dashboard sequence number the Settings page preview hands to the renderer via `show`, sent down together with the JSON snapshot.
    private(set) var sequence: UInt64 = 0
    /// Incremented when the dashboard in the renderer is no longer the copy the caller last pushed (another screen pushed a dashboard);
    /// each screen uses this to push its own dashboard again.
    private(set) var simulatorEpoch: UInt64 = 0
    enum Client { case deviceWindow, settingsPreview }
    private var boardClient: Client?

    private init?() {
        guard let url = Self.libraryURL else {
            Self.logUnavailable("reason=no-frameworks-dir")
            return nil
        }
        guard let library = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else {
            let detail = dlerror().map { String(cString: $0) } ?? "unknown"
            Self.logUnavailable("reason=dlopen-failed detail=\(detail)")
            return nil
        }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let value = dlsym(library, name) else {
                Self.logUnavailable("reason=missing-symbol symbol=\(name)")
                return nil
            }
            return unsafeBitCast(value, to: type)
        }
        guard let initialize = symbol("nm_screen_init", as: (@convention(c) () -> Int32).self),
              let frame = symbol("nm_screen_frame", as: (@convention(c) (UInt32) -> UnsafeRawPointer?).self),
              let submit = symbol("nm_screen_snapshot", as: (@convention(c) (UnsafePointer<CChar>) -> Int32).self),
              let keyPress = symbol("nm_screen_key", as: (@convention(c) (UInt32) -> Void).self),
              let holdDirection = symbol("nm_screen_hold", as: (@convention(c) (Int32) -> Void).self),
              let intent = symbol("nm_screen_intent", as: (@convention(c) () -> UnsafePointer<CChar>?).self),
              let focus = symbol("nm_screen_focus", as: (@convention(c) () -> UInt64).self),
              let detail = symbol("nm_screen_detail", as: (@convention(c) () -> Int32).self),
              let select = symbol("nm_screen_select", as: (@convention(c) (UInt64, Int32) -> Void).self),
              let taskState = symbol("nm_screen_task_state", as: (@convention(c) (UnsafePointer<UInt8>?, UInt32, UInt64) -> Int32).self),
              let beginMirrorSessionFunction = symbol("nm_screen_task_state_begin_connection", as: (@convention(c) () -> Void).self),
              let resetMirrorFunction = symbol("nm_screen_task_state_reset", as: (@convention(c) () -> Void).self) else {
            return nil
        }
        guard initialize() == 1 else {
            Self.logUnavailable("reason=init-failed")
            return nil
        }
        self.frame = frame
        self.submit = submit
        self.keyPress = keyPress
        self.holdDirection = holdDirection
        self.intent = intent
        self.focusFunction = focus
        self.detailFunction = detail
        self.selectFunction = select
        self.taskState = taskState
        self.beginMirrorSessionFunction = beginMirrorSessionFunction
        self.resetMirrorFunction = resetMirrorFunction
    }

    /// Fixed prefix `firmware preview unavailable`, used to distinguish the preview fallback from the normal path.
    private static func logUnavailable(_ detail: String) {
        SlashVibeLog.log("firmware preview unavailable \(detail)", category: .display, level: .error)
    }

    /// The rendering library's JSON requires a numeric task provider, task ID, and numeric status.
    func show(_ snapshot: TaskBoardSnapshot, for client: Client) {
        if boardClient != client {
            boardClient = client
            simulatorEpoch &+= 1
        }
        sequence += 1
        let board = snapshot.usingBundledRendererTaskProviderCodes()
        let states: [BoardState: Int] = [.idle: 0, .run: 1, .check: 2, .input: 3, .approve: 4, .error: 5]
        do {
            var root = try JSONSerialization.jsonObject(with: JSONEncoder().encode(board)) as! [String: Any]
            var cards = root["cards"] as! [[String: Any]]
            for index in cards.indices {
                let card = board.cards[index]
                cards[index]["taskID"] = TaskCardInteractionIdentifiers.taskID(for: card.id)
                cards[index]["state"] = states[card.boardState]!
            }
            // Top bar quota: same as the exploration version, taking the dashboard's tokenMetrics, with the provider replaced by the firmware number (1 Claude, 2 Codex).
            if let providers = board.tokenMetrics?.providers {
                var metrics = (root["tokenMetrics"] as? [String: Any])?["providers"] as? [[String: Any]] ?? []
                for index in metrics.indices {
                    metrics[index]["provider"] = providers[index].provider.rawValue.lowercased().contains("codex") ? 2 : 1
                }
                root["metrics"] = metrics
            }
            root["cards"] = cards
            root["sequence"] = sequence
            let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            let accepted = String(decoding: data, as: UTF8.self).withCString { submit($0) }
            precondition(accepted == 1, "Firmware snapshot rejected")
        } catch {
            preconditionFailure("Firmware snapshot encoding failed: \(error)")
        }
    }

    /// Switch for the device mirror session; semantics see `DeviceMirrorRenderer`.
    public func beginDeviceMirrorSession() { beginMirrorSessionFunction() }
    public func resetDeviceMirrorSession() { resetMirrorFunction() }

    /// Device downlink: feeds the same V6 snapshot transaction as the real device (device-side behavior is identical to the real device, see mirror_pipeline_test).
    /// Returns whether the rendering library accepted it; when rejected the caller discards the transaction chain, and the next dashboard change automatically turns into a full snapshot.
    public func submit(downlink payload: Data, frameSequence: UInt64) -> Bool {
        payload.withUnsafeBytes { bytes in
            taskState(bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), UInt32(payload.count), frameSequence) == 1
        }
    }

    /// Current frame (XRGB8888); nil when the picture has not changed. When `keepIntents` is false the firmware intent is also taken along the way (the Settings page preview does not respond to intents).
    func currentFrame(keepIntents: Bool = false) -> CGImage? {
        let milliseconds = UInt32(truncatingIfNeeded: UInt64((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))
        guard let pixels = frame(milliseconds) else { return nil }
        if !keepIntents { _ = intent() }
        let data = Data(bytes: pixels, count: Self.width * Self.height * 4)
        guard let provider = CGDataProvider(data: data as CFData) else { preconditionFailure("Missing framebuffer") }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Self.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Take one firmware intent and convert it into a device-semantic interaction; nil when there is none or it is malformed.
    /// Intent JSON (`nm_screen_intent`): kind 1 = answer a pending question, 2 = open a session.
    public func takeIntent() -> ScreenSemanticInteractionAction? {
        guard let pointer = intent(),
              let firmware = try? JSONDecoder().decode(
                  FirmwareIntent.self, from: Data(String(cString: pointer).utf8)),
              firmware.taskID != 0, firmware.snapshotSequence != 0 else { return nil }
        switch firmware.kind {
        case 2:
            return ScreenSemanticInteractionAction(
                kind: .openHostSession, taskID: firmware.taskID, snapshotSequence: firmware.snapshotSequence)
        case 1 where firmware.waitingID != 0 && firmware.optionID != 0:
            return ScreenSemanticInteractionAction(
                kind: .submitWaitingOption,
                optionKind: firmware.optionKind == 1 ? .other : firmware.optionKind == 2 ? .navigationBack : .normal,
                taskID: firmware.taskID, snapshotSequence: firmware.snapshotSequence,
                waitingID: firmware.waitingID, optionID: firmware.optionID)
        default:
            return nil
        }
    }
    /// The firmware's currently selected task (0 = none) and whether it is on the detail page.
    public func focusedTaskID() -> UInt64 { focusFunction() }
    public func isShowingDetail() -> Bool { detailFunction() != 0 }
    func select(_ taskID: UInt64, detail: Bool) { selectFunction(taskID, detail ? 1 : 0) }

    /// One physical key edge received by the dashboard page. The page consumes only the press edge: KEY2 is Return (10), KEY3 is Esc (27);
    /// the voice key and the release edges of all keys are not consumed by the page.
    public func key(_ kind: ScreenPhysicalInputKind) {
        switch kind {
        case .key2Down: keyPress(10)
        case .key3Down: keyPress(27)
        case .key1Down, .key1Up, .key2Up, .key3Up: break
        }
    }

    /// One joystick direction change received by the dashboard page: left/right are single clicks (left 20, right 19), up/down are holds (-1 up, 1 down),
    /// and return-to-center is release (0).
    public func joystick(_ direction: ScreenJoystickDirection) {
        switch direction {
        case .left: keyPress(20)
        case .right: keyPress(19)
        case .up: holdDirection(-1)
        case .down: holdDirection(1)
        case .center: holdDirection(0)
        }
    }
}


/// Firmware intent JSON (`nm_screen_intent`).
private struct FirmwareIntent: Decodable {
    var kind: Int
    var optionKind: Int
    var taskID: UInt64
    var snapshotSequence: UInt64
    var waitingID: UInt64
    var optionID: UInt64
}


extension DeviceFirmwareRenderer: DeviceMirrorRenderer {}
