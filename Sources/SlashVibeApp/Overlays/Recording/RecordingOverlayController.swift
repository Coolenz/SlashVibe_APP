import AppKit
import SlashVibeDeviceProtocols
import Combine
import SlashVibeApplication
import SlashVibeDomain
import SwiftUI

@MainActor
final class RecordingOverlayController: NSObject {
    private let panelHost: SwiftUIFloatingPanelHost<RecordingOverlayView>
    private let capsulePresentation: VoiceCapsulePresentation
    private let coordinator: VoiceSessionCoordinator
    private var cancellables: Set<AnyCancellable> = []
    private var presentationRevision = 0
    private var resultDismissal: DispatchWorkItem?

    private var panel: NSPanel { panelHost.panel }

    init(coordinator: VoiceSessionCoordinator) {
        self.coordinator = coordinator
        let capsulePresentation = VoiceCapsulePresentation()
        self.capsulePresentation = capsulePresentation
        self.panelHost = SwiftUIFloatingPanelHost(
            rootView: RecordingOverlayView(coordinator: coordinator, presentation: capsulePresentation),
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 144),
            configure: { panel, hostingController in
                panel.isFloatingPanel = true
                panel.level = .statusBar
                panel.backgroundColor = .clear
                panel.isOpaque = false
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.ignoresMouseEvents = false
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                panel.contentView?.wantsLayer = true
                panel.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
                _ = hostingController
            },
            reposition: { panel in
                Self.reposition(panel)
            }
        )

        super.init()
        bindCoordinator()
    }

    private func bindCoordinator() {
        coordinator.$snapshot
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                self?.handleSnapshotChange(snapshot)
            }
            .store(in: &cancellables)
    }

    private func handleSnapshotChange(_ snapshot: VoiceSessionSnapshot) {
        presentationRevision += 1
        resultDismissal?.cancel()
        resultDismissal = nil
        // The terminal-state empty projection only takes the hiding duty: it carries no content and must not drive a capsule redraw —
        // during the fade-out animation the content must stay frozen on the previous frame (VoiceCapsulePresentation.isDismissal).
        guard !VoiceCapsulePresentation.isDismissal(state: snapshot.state, message: snapshot.userMessage) else {
            hidePanel(animated: true)
            return
        }
        capsulePresentation.update(
            mode: VoiceCapsulePresentation.mode(state: snapshot.state, message: snapshot.userMessage),
            notice: VoiceCapsulePresentation.notice(state: snapshot.state, message: snapshot.userMessage),
            completionMessage: snapshot.userMessage,
            samples: coordinator.audioLevelWindow,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        switch snapshot.state {
        case .idle:
            // A pure-hiding idle snapshot has already short-circuited above; an idle reaching here always carries a result message.
            guard snapshot.userMessage != nil else { return }
            showPanel()
            let revision = presentationRevision
            // Presentation lifetime only; the coordinator keeps the actual outcome.
            let dismissal = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.presentationRevision == revision else { return }
                    self.hidePanel(animated: true)
                }
            }
            resultDismissal = dismissal
            let delivered = capsulePresentation.snapshot.mode == .delivered || capsulePresentation.snapshot.mode == .clipboard
            DispatchQueue.main.asyncAfter(deadline: .now() + (delivered ? capsulePresentation.successDismissalDelay() : 5), execute: dismissal)
        case .preparing, .connecting, .recording, .finalizing, .failed:
            showPanel()
        }
    }

    private func showPanel() {
        panelHost.prepareForDisplay()
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    private func hidePanel(animated: Bool) {
        guard panel.isVisible else { return }

        let revision = presentationRevision
        if animated {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.18
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.presentationRevision == revision else { return }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                }
            })
        } else {
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
    }

    private static func reposition(_ panel: NSPanel) {
        let targetScreen = currentScreen() ?? NSScreen.main
        guard let screen = targetScreen else { return }

        let frame = panel.frame
        let x = screen.frame.midX - frame.width / 2
        // Above the Dock, shared by capture, processing and result hints.
        let y = screen.visibleFrame.minY + 76 - (frame.height - 72) / 2
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private static func currentScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { screen in
            screen.frame.contains(mouseLocation)
        }
    }
}

struct RecordingOverlayView: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var coordinator: VoiceSessionCoordinator
    var presentation: VoiceCapsulePresentation? = nil

    var body: some View {
        let _ = interfaceLocale
        VoiceCapsule(state: coordinator.snapshot.state, samples: coordinator.audioLevelWindow,
                     message: coordinator.snapshot.userMessage, presentation: presentation)
            .padding(48)
            .debugUIHotReloadable()
    }
}
