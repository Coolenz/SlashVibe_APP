import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Task interaction binding table inside an applied publication: taskID → interaction snapshot.
///
/// Admission is keyed by object identity — 0x1D semantic actions, voice targets, and tutorial scrolling all hit this table by taskID;
/// the snapshotSequence reported back by the device is used only for log diagnostics and does not take part in admission (the projection sequence number moves with time-consuming display
/// of second-level scrolling, so opening a window by sequence number would wrongly kill legitimate actions sent after dwelling on the page). The whole table is
/// replaced on every applied publication: a card disappearing unbinds it; when multiple cards appear with the same taskID that taskID is not bound (the defense against
/// hash collisions and duplicate cards).
struct PublishedInteractionBindings: Equatable {
    private(set) var interactionsByTaskID: [UInt64: TaskCardInteractionSnapshot] = [:]

    mutating func record(_ board: TaskBoardSnapshot?) {
        var grouped: [UInt64: [TaskCardInteractionSnapshot]] = [:]
        for card in board?.cards ?? [] {
            guard let interaction = card.interaction else { continue }
            grouped[TaskCardInteractionIdentifiers.taskID(for: card.id), default: []].append(interaction)
        }
        interactionsByTaskID = Dictionary(
            uniqueKeysWithValues: grouped.compactMap { taskID, interactions in
                interactions.count == 1 ? (taskID, interactions[0]) : nil
            }
        )
    }

    func binding(forTaskID taskID: UInt64) -> TaskCardInteractionSnapshot? {
        interactionsByTaskID[taskID]
    }

    func hasSelectableWaitingOptions(forTaskID taskID: UInt64) -> Bool {
        guard let interaction = binding(forTaskID: taskID) else { return false }
        return interaction.kind == .waiting && !interaction.options.isEmpty
    }

    mutating func removeAll() {
        interactionsByTaskID.removeAll()
    }
}
