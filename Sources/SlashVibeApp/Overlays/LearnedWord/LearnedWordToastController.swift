import AppKit
import Combine
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// On-the-spot notice for automatic word learning: above the position of the recording capsule, a line pops up "Added to dictionary: …  Undo", and disappears after a few seconds.
/// A standalone overlay that does not go through the dictation session state; undo = delete the word learned this time (the dictionary remembers not to add it back automatically).
@MainActor
final class LearnedWordToastController {
    private let model = LearnedWordToastModel()
    private let dictionary: UserDictionaryCoordinator
    private let panelHost: SwiftUIFloatingPanelHost<LearnedWordToastView>
    private var dismissal: DispatchWorkItem?

    init(dictionary: UserDictionaryCoordinator) {
        self.dictionary = dictionary
        let model = self.model
        var undo: (() -> Void)?
        panelHost = SwiftUIFloatingPanelHost(
            rootView: LearnedWordToastView(model: model, onUndo: { undo?() }),
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 48),
            configure: { panel, _ in
                panel.isFloatingPanel = true
                panel.level = .statusBar
                panel.backgroundColor = .clear
                panel.isOpaque = false
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            },
            reposition: { panel in Self.reposition(panel) }
        )
        undo = { [weak self] in self?.undoLastLearned() }
    }

    func show(_ learned: [UserDictionaryEntry]) {
        guard !learned.isEmpty else { return }
        model.entries = learned
        panelHost.prepareForDisplay()
        panelHost.panel.orderFrontRegardless()
        scheduleDismissal(after: 5)
    }

    private func undoLastLearned() {
        let entries = model.entries
        hide()
        Task {
            for entry in entries {
                do {
                    try await dictionary.deleteWord(id: entry.id)
                } catch {
                    SlashVibeLog.log("auto-learn undo failed for one word: \(error)", category: .voice, level: .warning)
                }
            }
        }
    }

    private func scheduleDismissal(after seconds: TimeInterval) {
        dismissal?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.hide() } }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hide() {
        dismissal?.cancel()
        dismissal = nil
        panelHost.panel.orderOut(nil)
    }

    /// The recording capsule is about 76pt above the Dock; the notice goes above it, so the two do not overlap even when both appear.
    private static func reposition(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let frame = panel.frame
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - frame.width / 2, y: screen.visibleFrame.minY + 150))
    }
}

@MainActor
final class LearnedWordToastModel: ObservableObject {
    @Published var entries: [UserDictionaryEntry] = []
}

struct LearnedWordToastView: View {
    @ObservedObject var model: LearnedWordToastModel
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Text(AppCopy.learnedWords(model.entries.map(\.word).joined(separator: "\u{3001}"))) // separator is the Chinese enumeration comma
                .font(Typography.Compact.caption())
                .foregroundStyle(Color.white)
                .lineLimit(1).truncationMode(.tail)
            Button(AppCopy.undo, action: onUndo)
                .buttonStyle(.svText)
                .font(Typography.Compact.caption().weight(.semibold))
                .foregroundStyle(Theme.Colors.accentGreen)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.88)))
        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
        .fixedSize()
        .padding(8)
    }
}
