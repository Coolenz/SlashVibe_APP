import Foundation

/// Projection of a bot's most recent conversation round, for mapping to the Agent Monitor session and turn.
public struct GrokBotTurnSnapshot: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case working
        case completed
        case needsInput(kind: GrokBotEntry.RequestKind, label: String)
    }

    /// The `requestId` of the user message; `seq:<n>` when missing.
    public let turnKey: String
    public let prompt: String
    public let startedAt: Date?
    public let latestReply: String?
    /// Timestamp of the last record of this turn (falls back to `startedAt` when there is no timestamp).
    public let lastActivityAt: Date?
    public let state: State
}

public enum GrokBotTurnProjection {
    /// No user message → nil.
    ///
    /// Cache only: when a bot replies once and then keeps working it is judged completed (a known limitation, same as the exploration build's cache rule).
    public static func latestTurn(_ entries: [GrokBotEntry]) -> GrokBotTurnSnapshot? {
        guard let start = entries.lastIndex(where: { if case .userMessage = $0 { true } else { false } }),
              case .userMessage(let meta, let prompt) = entries[start] else { return nil }
        let after = entries[entries.index(after: start)...]
        let latestReply = after.reversed().lazy.compactMap { entry -> String? in
            if case .botText(_, let text) = entry, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            return nil
        }.first

        let state: GrokBotTurnSnapshot.State
        if !after.contains(where: \.isBotOutput) {
            state = .working
        } else if let pending = pendingRequest(after, isLastEntry: { $0 == entries.count - 1 }) {
            state = .needsInput(kind: pending.kind, label: pending.label)
        } else {
            state = .completed
        }
        return GrokBotTurnSnapshot(
            turnKey: meta.requestID ?? "seq:\(meta.seq)",
            prompt: prompt,
            startedAt: meta.at,
            latestReply: latestReply,
            lastActivityAt: after.reversed().lazy.compactMap(\.meta.at).first ?? meta.at,
            state: state
        )
    }

    /// secret / email waiting until handled; a form / widget counts as waiting only if it is the last record of the whole log,
    /// because the user continuing to speak after it is treated as abandoning that form (the cache has no explicit abandon marker).
    private static func pendingRequest(
        _ entries: ArraySlice<GrokBotEntry>, isLastEntry: (Int) -> Bool
    ) -> (kind: GrokBotEntry.RequestKind, label: String)? {
        for index in entries.indices.reversed() {
            guard case .botRequest(_, let kind, let label, let answered) = entries[index], !answered else { continue }
            switch kind {
            case .secret, .emailOffer:
                return (kind, label)
            case .userForm, .widget:
                if isLastEntry(index) { return (kind, label) }
            case .connector:
                continue
            }
        }
        return nil
    }
}
