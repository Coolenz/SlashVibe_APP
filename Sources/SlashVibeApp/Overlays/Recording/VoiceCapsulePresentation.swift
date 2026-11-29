import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Animation timing and the currently visible notice content. The live panel
/// has a single writer (RecordingOverlayController); the view renders notice
/// content from here, never from live coordinator props, so a dismissal
/// snapshot cannot repaint the capsule mid-fade.
@MainActor
final class VoiceCapsulePresentation: ObservableObject {
    enum Mode: Equatable { case capture, processing, delivered, clipboard, notice }
    /// Notice capsule content. `.hidden` = nothing to render; keeping the
    /// previous snapshot value during panel dismissal freezes the last frame.
    enum Notice: Equatable {
        case hidden
        case failure(UserFacingMessage?)
    }
    struct Snapshot {
        var mode: Mode = .notice
        var notice: Notice = .hidden
        var completionMessage: UserFacingMessage?
        var processingStartedAt: Date?
        var collapseStartedAt: Date?
        var beams: [CGFloat] = []
        var reduceMotion = false
    }
    @Published private(set) var snapshot = Snapshot()
    private var initialized = false

    static let formationDuration: TimeInterval = 0.64
    static let collapseDuration: TimeInterval = 0.25
    static let checkDuration: TimeInterval = 0.28
    static let successHoldDuration: TimeInterval = 0.4
    static let clipboardHoldDuration: TimeInterval = 3

    static func mode(state: VoiceSessionState, message: UserFacingMessage?) -> Mode {
        if state == .failed || message?.key.hasPrefix("voice.error.") == true { return .notice }
        if message?.key == "voice.outcome.copied" || message?.key == "voice.outcome.copiedPolishFailed" { return .clipboard }
        if message?.key == "voice.outcome.pasted" || message?.key == "voice.outcome.pastedPolishFailed" { return .delivered }
        if state == .finalizing || message?.key == "voice.hint.audioIdle" { return .processing }
        return VoiceCapsule.showsWaveform(state: state, message: message) ? .capture : .notice
    }

    /// The terminal empty projection (idle, no message) carries no renderable
    /// content: it only orders the panel away. Callers must hide the panel
    /// without updating this presentation, so the fade-out keeps the last
    /// visible frame instead of painting an empty idle capsule.
    static func isDismissal(state: VoiceSessionState, message: UserFacingMessage?) -> Bool {
        state == .idle && message == nil
    }

    static func notice(state: VoiceSessionState, message: UserFacingMessage?) -> Notice {
        guard state == .failed || message?.key.hasPrefix("voice.error.") == true else { return .hidden }
        return .failure(message)
    }

    func update(mode: Mode, notice: Notice = .hidden, completionMessage: UserFacingMessage? = nil, samples: [AudioLevelSample], reduceMotion: Bool, now: Date = Date()) {
        guard !initialized || snapshot.mode != mode || snapshot.notice != notice || snapshot.completionMessage != completionMessage || snapshot.reduceMotion != reduceMotion else { return }
        var next = snapshot
        next.mode = mode
        next.notice = mode == .notice ? notice : .hidden
        next.completionMessage = mode == .clipboard ? completionMessage : nil
        next.reduceMotion = reduceMotion
        switch mode {
        case .capture, .notice:
            next.processingStartedAt = nil
            next.collapseStartedAt = nil
            next.beams = []
        case .processing:
            if next.processingStartedAt == nil {
                next.processingStartedAt = now
                next.beams = (0..<9).map { RecordingOverlayMotion.beamLength(index: $0, samples: samples) }
            }
            next.collapseStartedAt = nil
        case .delivered, .clipboard:
            if !initialized {
                // A static success preview has no preceding recording to animate.
                next.processingStartedAt = now.addingTimeInterval(-Self.formationDuration - Self.collapseDuration)
                next.collapseStartedAt = now.addingTimeInterval(-Self.collapseDuration - Self.checkDuration)
            } else {
                if next.processingStartedAt == nil {
                    next.processingStartedAt = now
                    next.beams = (0..<9).map { RecordingOverlayMotion.beamLength(index: $0, samples: samples) }
                }
                guard let start = next.processingStartedAt else { preconditionFailure("Capsule formation must precede completion") }
                next.collapseStartedAt = reduceMotion ? now : max(now, start.addingTimeInterval(Self.formationDuration))
            }
        }
        initialized = true
        snapshot = next
    }

    func successDismissalDelay(now: Date = Date()) -> TimeInterval {
        guard (snapshot.mode == .delivered || snapshot.mode == .clipboard), let collapse = snapshot.collapseStartedAt else { return 0 }
        let checkAppears = snapshot.reduceMotion ? collapse : collapse.addingTimeInterval(Self.collapseDuration)
        return max(0, checkAppears.addingTimeInterval(snapshot.mode == .clipboard ? Self.clipboardHoldDuration : Self.successHoldDuration).timeIntervalSince(now))
    }

    func frame(at date: Date) -> Frame {
        guard snapshot.mode == .processing || (snapshot.mode == .delivered || snapshot.mode == .clipboard),
              let start = snapshot.processingStartedAt else { return Frame() }
        let elapsed = max(0, date.timeIntervalSince(start))
        let formation = snapshot.reduceMotion ? 1 : min(1, elapsed / Self.formationDuration)
        var collapse: Double = 0
        var check: Double = 0
        if let collapseStart = snapshot.collapseStartedAt {
            let finishing = date.timeIntervalSince(collapseStart)
            collapse = snapshot.reduceMotion ? 1 : max(0, min(1, finishing / Self.collapseDuration))
            check = snapshot.reduceMotion ? 1 : max(0, min(1, (finishing - Self.collapseDuration) / Self.checkDuration))
        }
        var spin = snapshot.reduceMotion ? 0 : (elapsed < Self.formationDuration
            ? 2 * .pi * formation
            : 2 * .pi + (elapsed - Self.formationDuration) * 2 * .pi / 0.9)
        if !snapshot.reduceMotion, let collapseStart = snapshot.collapseStartedAt, date >= collapseStart {
            let waiting = max(0, collapseStart.timeIntervalSince(start) - Self.formationDuration)
            spin = 2 * .pi + waiting * 2 * .pi / 0.9 + .pi * 0.6 * collapse
        }
        return Frame(formation: formation, collapse: collapse, check: check, spin: spin)
    }

    struct Frame {
        var formation: Double = 0
        var collapse: Double = 0
        var check: Double = 0
        var spin: Double = 0
        var width: CGFloat { 144 - 96 * RecordingOverlayMotion.cubicEase(formation) }
    }
}
