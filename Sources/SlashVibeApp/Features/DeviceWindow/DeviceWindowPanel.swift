import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

enum DeviceWindowSize {
    static let width: CGFloat = 432
    static let height: CGFloat = 259.2
    static let toolbarHeight: CGFloat = 24
    static let controlsHeight: CGFloat = 36

    static let scales: [CGFloat] = [1, 1.5, 2]

    static func panelHeight(scale: CGFloat) -> CGFloat { height * scale + toolbarHeight + controlsHeight }
}

/// The simulated device's switch and its occupation of the firmware renderer. The simulated device is off by default (Settings › Developer).
/// The renderer serves only one screen at a time: when the switch is on and the window is showing it belongs to the simulated device, and the Settings page's ordering preview
/// yields accordingly; while the switch is off the simulated device does not touch the renderer.
@MainActor
final class DeviceWindowPresence: ObservableObject {
    static let shared = DeviceWindowPresence()
    @Published fileprivate(set) var isEnabled = false
    @Published fileprivate(set) var isVisible = false
    var ownsRenderer: Bool { isEnabled && isVisible }
    private init() {}
}

/// Simulated device: acts as a SlashVibe on the Mac and does not mirror the real device. The built-in picture is drawn by the real firmware rendering library,
/// the plugin picture shows the frame of the plugin on the device slot, and the two are switched by key 4.
/// It is a device endpoint (ADR 0008 "device endpoint mutual exclusion" decision): when present and the real device is not ready it takes over the device service,
/// and both keys and plugin on-screen content belong to it; when the real device is ready it yields, and the window is read-only monitoring — the picture continues as usual and input is disabled.
/// It is shown with monitoring startup only after the Settings › Developer switch is on (layout same as the exploration version); once the user hides it, that is remembered and later launches
/// no longer open it automatically; reopen it from the menu "Window › Show Simulated Device".
@MainActor
final class DeviceWindowPanel {
    static let shared = DeviceWindowPanel()
    private let host: SwiftUIFloatingPanelHost<DeviceWindowContent>
    private let placement: FloatingPanelPlacementState
    private let state = DeviceWindowState()
    /// The simulated device itself, injected by Composition at `bind`; the window is just one client of it.
    private var device: SimulatedDevice?
    private let presence = DeviceWindowPresence.shared
    /// Injected by Composition at `bind`; before injection it is treated as "not hidden".
    private var defaults: UserDefaults?
    /// Whether monitoring is in the started state (gate activated); used to show immediately when the switch is turned on while monitoring is running.
    private var isActivated = false
    private var applicationObservers: [NSObjectProtocol] = []
    private var endpointTask: Task<Void, Never>?
    private var lastPanelFrame: NSRect?
    private var hasBeenPlaced = false
    private var keyboardMonitor: Any?

    private init() {
        let placement = FloatingPanelPlacementState(anchor: .topCenter(offset: 40))
        self.placement = placement
        let state = self.state
        host = SwiftUIFloatingPanelHost(
            rootView: DeviceWindowContent(state: state, onDragEnded: { placement.recordUserPlacedOrigin($0) }),
            contentRect: NSRect(x: 0, y: 0, width: DeviceWindowSize.width, height: DeviceWindowSize.panelHeight(scale: 1)),
            canBecomeKey: true,
            // Not handed to generic positioning: after every SwiftUI layout it clamps the window back to the screen containing its center point, so it could not be dragged across a screen boundary.
            // The first display goes to the default position, and afterward it stays wherever the user drags it (including a secondary display).
            placementState: nil,
            configure: { panel, _ in
                panel.title = AppCopy.deviceWindowTitle
                // Normal level: can be covered by other windows and returns to the front on click.
                panel.isFloatingPanel = false
                panel.level = .normal
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = true
                panel.hidesOnDeactivate = false
                panel.collectionBehavior = [.fullScreenAuxiliary]
            }
        )
        applicationObservers = [
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: host.panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lastPanelFrame = self?.host.panel.frame }
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: host.panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keepTopLeftAfterResize() }
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: host.panel, queue: .main) { [weak self] _ in
                // After the panel is no longer the key window it cannot receive key-up: held arrow keys and keys return to released.
                MainActor.assumeIsolated { self?.state.endSustainedInput() }
            },
        ]
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.deviceKeyboardInput(event) == true }
            return consumed ? nil : event
        }
    }

    /// The keyboard in the panel is the simulated device's physical input, independent of whether the screen shows the built-in or the plugin picture: arrow keys act as the joystick,
    /// Return = key 2 (confirm), Esc = key 3 (back). New presses are received only while the simulated device has taken over the device service; releases are not subject to
    /// these two conditions — if the takeover state or modifier keys change while held, the joystick and keys must also return to released.
    /// Returning true means the event was consumed by the device.
    private func deviceKeyboardInput(_ event: NSEvent) -> Bool {
        let keyCode = event.keyCode
        let isArrowKey = [123, 124, 125, 126].contains(keyCode)
        guard event.window === host.panel, isArrowKey || [36, 53].contains(keyCode) else { return false }
        let isDown = event.type == .keyDown
        if isDown {
            guard state.isSimulatorActive,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
            // The system's key repeat is not a new press edge.
            guard !event.isARepeat else { return true }
        }
        if isArrowKey {
            state.setDirection(keyCode, pressed: isDown)
        } else {
            state.setKey(keyCode == 36 ? 2 : 3, pressed: isDown)
        }
        return true
    }

    /// The top and bottom bar heights are fixed; when the window size changes the top-left corner is pinned so the screen does not jump up and down.
    private func keepTopLeftAfterResize() {
        let panel = host.panel
        defer { lastPanelFrame = panel.frame }
        guard let previous = lastPanelFrame, previous.height != panel.frame.height else { return }
        let origin = NSPoint(x: previous.minX, y: previous.maxY - panel.frame.height)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    func bind(display: DisplayCoordinator, availability: DeviceServiceAvailabilityObserver,
              device: SimulatedDevice, defaults: UserDefaults,
              plugins: DevicePluginStore) {
        self.defaults = defaults
        let enabled = defaults.bool(forKey: AppPreferenceKeys.DeviceWindow.enabled)
        presence.isEnabled = enabled
        self.device = device
        state.device = device
        state.bind(defaults: defaults)
        state.plugins = plugins
        state.availability = availability
        device.bind(snapshots: display.$screenSnapshot.map(\.lastSnapshot).removeDuplicates().eraseToAnyPublisher())
        syncSimulatedPresence()
        endpointTask?.cancel()
        endpointTask = Task { [weak self] in
            let endpoints = await availability.makeEndpointStream()
            guard let self else { return }
            for await endpoint in endpoints {
                let simulatorActive = endpoint == .simulator
                guard simulatorActive != self.state.isSimulatorActive else { continue }
                self.state.setSimulatorActive(simulatorActive)
                if !simulatorActive { self.state.setVoiceKey(pressed: false) }
                // The device list changes with plug and unplug: refresh once when the simulated device takes over, so a just-connected device can be chosen in the menu.
                if simulatorActive { self.state.refreshAudioDevices() }
                SlashVibeLog.log("Device window \(Self.endpointName(endpoint)) active",
                                 category: .display, level: .info)
            }
        }
    }

    private static func endpointName(_ endpoint: DeviceServiceAvailabilityObserver.Endpoint?) -> String {
        switch endpoint {
        case .physicalDevice?: "device"
        case .simulator?: "simulator"
        case nil: "no endpoint"
        }
    }

    /// Simulated device present = switch on and window showing. Presence is arbitrated by the availability observer: when the real device is not ready
    /// a present simulated device takes over the device service, and yields when it leaves.
    private func syncSimulatedPresence() {
        let present = presence.isEnabled && presence.isVisible
        let availability = state.availability
        Task { await availability?.setSimulatorPresent(present) }
    }

    /// Monitoring starts: show if the switch is on and the user has not hidden it.
    func showOnActivation() {
        isActivated = true
        guard presence.isEnabled,
              defaults?.bool(forKey: AppPreferenceKeys.DeviceWindow.hiddenByUser) != true else { return }
        present()
    }

    /// User opens from the menu: later launches open it as usual too.
    func show() {
        guard presence.isEnabled else { return }
        defaults?.set(false, forKey: AppPreferenceKeys.DeviceWindow.hiddenByUser)
        present()
    }

    /// The Settings › Developer switch. On: clear the "has hidden" memory, and show immediately if monitoring is started; off: collapse and yield the renderer.
    func setEnabled(_ enabled: Bool) {
        guard enabled != presence.isEnabled else { return }
        defaults?.set(enabled, forKey: AppPreferenceKeys.DeviceWindow.enabled)
        presence.isEnabled = enabled
        if enabled {
            defaults?.set(false, forKey: AppPreferenceKeys.DeviceWindow.hiddenByUser)
            if isActivated { present() }
        } else {
            orderOut()
        }
    }

    private func present() {
        host.panel.title = AppCopy.deviceWindowTitle
        host.prepareForDisplay()
        // Move to the default position only on first display or when the display of the last position has been unplugged; otherwise keep the user's position (including a secondary display).
        let frame = host.panel.frame
        if !hasBeenPlaced || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            placement.place(host.panel)
            hasBeenPlaced = true
        }
        lastPanelFrame = host.panel.frame
        host.panel.orderFrontRegardless()
        presence.isVisible = true
        state.refreshAudioDevices()
        device?.takeRenderer()
        syncSimulatedPresence()
    }

    /// User tapped hide: remember it, and later launches no longer open it automatically.
    func hideByUser() {
        defaults?.set(true, forKey: AppPreferenceKeys.DeviceWindow.hiddenByUser)
        orderOut()
    }

    /// Monitoring deactivated (sign-out, onboarding incomplete): collapse, without changing the user's choice.
    func hideOnDeactivation() {
        isActivated = false
        orderOut()
    }

    private func orderOut() {
        state.setVoiceKey(pressed: false)
        // Reset the mirror session first, then announce the window as not visible: the dashboard the Settings preview pushes afterward must land on the JSON channel.
        device?.releaseRenderer()
        host.panel.orderOut(nil)
        presence.isVisible = false
        syncSimulatedPresence()
    }
}

private struct DeviceWindowContent: View {
    @ObservedObject var state: DeviceWindowState
    var onDragEnded: (CGPoint) -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            screen
                .frame(width: DeviceWindowSize.width * state.scale, height: DeviceWindowSize.height * state.scale)
            DeviceWindowControls(state: state)
                .frame(height: DeviceWindowSize.controlsHeight)
        }
        .frame(width: DeviceWindowSize.width * state.scale, height: DeviceWindowSize.panelHeight(scale: state.scale))
        .background(Color.black)
        .clipped()
    }

    private var toolbar: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: "keyboard")
                .help(AppCopy.deviceWindowKeyboardHint)
                .accessibilityLabel(AppCopy.deviceWindowKeyboardHint)
            Text(AppCopy.deviceWindowTitle)
            Spacer()
            audioMenu(AppCopy.deviceWindowMicrophone, icon: "mic", selection: $state.microphoneUID,
                      devices: state.inputDevices)
            audioMenu(AppCopy.deviceWindowSpeaker, icon: "speaker.wave.2", selection: $state.speakerUID,
                      devices: state.outputDevices)
            sizeMenu
            toolbarButton("chevron.down", AppCopy.deviceWindowHide) { DeviceWindowPanel.shared.hideByUser() }
        }
        .font(Typography.micro(.medium))
        .foregroundStyle(Theme.Colors.textMuted)
        .padding(.horizontal, Theme.Spacing.md)
        .frame(height: DeviceWindowSize.toolbarHeight)
        .background { IslandPanelDragHandle(onDragEnded: onDragEnded) }
    }

    /// What the screen draws: read the display source published by the screen display service — if the slot holds a plugin (live picture or name picture), show its frame;
    /// wait when the selected plugin has no picture yet; the built-in source is drawn by the firmware rendering library.
    @ViewBuilder private var screen: some View {
        if let plugins = state.plugins {
            DeviceWindowSlotScreen(plugins: plugins, state: state)
        } else {
            DeviceWindowBuiltinScreen(state: state)
        }
    }

    private var sizeMenu: some View {
        Menu {
            Picker(AppCopy.deviceWindowSize, selection: $state.scale) {
                ForEach(DeviceWindowSize.scales, id: \.self) { scale in
                    Text(verbatim: "\(scale.formatted())×").tag(scale)
                }
            }
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusable(false)
        .help(AppCopy.deviceWindowSize)
        .accessibilityLabel(AppCopy.deviceWindowSize)
    }

    private func toolbarButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(title)
        .accessibilityLabel(title)
    }

    /// Input and output device selection for the simulated device. To the host they are different devices from the system default input and output,
    /// so the user selects them here; choosing "Not selected" removes this socket.
    private func audioMenu(_ title: String, icon: String, selection: Binding<String>,
                           devices: [SlashVibeUACAudioDeviceDescriptor]) -> some View {
        Menu {
            Picker(title, selection: selection) {
                Text(AppCopy.deviceWindowAudioNotSelected).tag("")
                ForEach(devices) { device in
                    Text(verbatim: device.name).tag(device.uid)
                }
            }
        } label: {
            Image(systemName: icon)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusable(false)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Content of the device slot. The screen display service's state is subscribed from here: when the slot changes holder, the screen content follows.
private struct DeviceWindowSlotScreen: View {
    @ObservedObject var plugins: DevicePluginStore
    @ObservedObject var state: DeviceWindowState

    var body: some View {
        switch plugins.shownSource {
        case .plugin(let pluginID), .nameCard(let pluginID):
            SimulatedPluginScreen(pluginID: pluginID)
        case .builtin:
            DeviceWindowBuiltinScreen(state: state)
        case nil:
            DeviceWindowWaitingScreen()
        }
    }
}

/// Built-in source: the picture drawn by the firmware rendering library; when this build has no rendering library there is only a notice.
private struct DeviceWindowBuiltinScreen: View {
    @ObservedObject var state: DeviceWindowState

    var body: some View {
        if let renderer = DeviceFirmwareRenderer.shared, let device = state.device {
            DeviceWindowScreen(renderer: renderer, device: device, isSimulatorActive: state.isSimulatorActive)
        } else {
            DeviceWindowUnavailableScreen(explainsMissingLibrary: DeviceFirmwareRenderer.shared == nil)
        }
    }
}

/// The picture of the plugin on the device slot: the frame most recently handed to the device link (the plugin draws it itself, or the host displays its name
/// picture); wait for a picture when there is none yet.
private struct SimulatedPluginScreen: View {
    let pluginID: String
    @ObservedObject private var previews = PluginScreenPreviewStore.shared

    var body: some View {
        Group {
            if let image = previews.image(for: pluginID) {
                Image(nsImage: image).resizable()
            } else {
                DeviceWindowWaitingScreen()
            }
        }
        .onAppear { previews.beginViewing(live: true) }
        .onDisappear { previews.endViewing(live: true) }
    }
}

/// Keys of the simulated device. The window holds a key for as long as the device key and joystick are held: physical keys have a press edge and a release edge, the joystick has deflection
/// and return-to-center, the keys and arrow keys in the window correspond one to one, and a click is a very short hold.
private struct DeviceWindowControls: View {
    @ObservedObject var state: DeviceWindowState

    /// The window accepts input only when the simulated device has taken over the device service. Keys can also be pressed when the screen shows a plugin: the destination is decided by the simulated device
    /// according to its current display mode; during streaming keys and joystick belong to the plugin on the slot, same as the real device.
    private var inputDisabled: Bool { !state.isSimulatorActive }

    var body: some View {
        HStack(spacing: 7) {
            // Same as the physical keys: from left to right, keys 4 · 3 · 2 · 1.
            sourceSwitchKey
            Group {
                key(AppCopy.deviceWindowKey3, glyph: "OnboardingHardwareCancel", number: 3)
                key(AppCopy.deviceWindowKey2, glyph: "OnboardingHardwareSend", number: 2)
                voiceKey
            }
            .disabled(inputDisabled).opacity(inputDisabled ? 0.45 : 1)
            Spacer(minLength: Theme.Spacing.md)
            Group {
                ForEach([("arrow.left", AppCopy.deviceWindowLeft, UInt16(123)), ("arrow.up", AppCopy.deviceWindowUp, UInt16(126)),
                         ("arrow.down", AppCopy.deviceWindowDown, UInt16(125)), ("arrow.right", AppCopy.deviceWindowRight, UInt16(124))],
                        id: \.0) { icon, label, code in
                    holdableKey(label: label, width: 25, onPressingChanged: { pressed in
                        state.setDirection(code, pressed: pressed)
                    }, appearance: {
                        Image(systemName: icon).frame(width: 25, height: 25)
                    })
                }
            }
            .disabled(inputDisabled).opacity(inputDisabled ? 0.45 : 1)
        }
        .font(Typography.caption(.medium))
        .foregroundStyle(Theme.Colors.textSecondary)
        .padding(.horizontal, Theme.Spacing.md)
        .background(Theme.Colors.cardFill)
    }

    /// Key 4 is the host's display source switch key and does not drive the built-in picture: it can also be pressed when the screen shows a plugin, otherwise there would be no way back to the built-in source.
    private var sourceSwitchKey: some View {
        Button { state.pressSourceSwitch() } label: {
            Image(systemName: "arrow.left.arrow.right")
                .frame(width: 28, height: 25)
        }
        .buttonStyle(.plain).focusable(false)
        .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: 5))
        .help(AppCopy.deviceWindowKey4).accessibilityLabel(AppCopy.deviceWindowKey4)
        .disabled(inputDisabled).opacity(inputDisabled ? 0.45 : 1)
    }

    /// Keys 2 and 3 in the window: hold-type like the physical keys; press reports a press edge, release reports a release edge.
    private func key(_ label: String, glyph: String, number: Int) -> some View {
        holdableKey(label: label, width: 28, onPressingChanged: { pressed in
            state.setKey(number, pressed: pressed)
        }, appearance: {
            keyGlyph(glyph)
        })
    }

    /// The voice key (KEY1) is hold-type like the physical keys: press edge starts recording, release edge sends (PTT), highlighted while held.
    private var voiceKey: some View {
        holdableKey(label: AppCopy.deviceWindowKey1, width: 28, onPressingChanged: { pressed in
            state.setVoiceKey(pressed: pressed)
        }, appearance: {
            keyGlyph("OnboardingHardwareDictate")
                .foregroundStyle(state.isVoiceKeyHeld ? Theme.Colors.logoAccent : Theme.Colors.textSecondary)
        })
    }

    private func keyGlyph(_ glyph: String) -> some View {
        Image(glyph).resizable().scaledToFit().frame(width: 15, height: 15)
    }

    /// Appearance and gesture of a hold-type key: callback true on press and false on release — releasing after moving off the key also counts as release.
    private func holdableKey<Appearance: View>(
        label: String,
        width: CGFloat,
        onPressingChanged: @escaping (Bool) -> Void,
        @ViewBuilder appearance: () -> Appearance
    ) -> some View {
        appearance()
            .frame(width: width, height: 25)
            .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onLongPressGesture(
                minimumDuration: 0, maximumDistance: 20, perform: {},
                onPressingChanged: onPressingChanged)
            .help(label)
            .accessibilityLabel(label)
            .focusable(false)
    }
}
