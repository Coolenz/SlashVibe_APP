import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Pure presentation of the existing capture/ASR state. The microphone starts
/// before the server handshake; never hold its waveform behind Connecting text.
struct VoiceCapsule: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var presentation: VoiceCapsulePresentation
    private let usesExternalPresentation: Bool
    let state: VoiceSessionState
    let samples: [AudioLevelSample]
    let message: UserFacingMessage?

    init(state: VoiceSessionState, samples: [AudioLevelSample], message: UserFacingMessage?,
         presentation: VoiceCapsulePresentation? = nil) {
        self.state = state
        self.samples = samples
        self.message = message
        usesExternalPresentation = presentation != nil
        _presentation = StateObject(wrappedValue: presentation ?? VoiceCapsulePresentation())
    }

    // Capture/processing use a stable envelope. Failure notices keep the same
    // height and expand to fit the longer of the two localized lines.
    static let referenceScale: CGFloat = 0.75
    nonisolated static func size(state: VoiceSessionState, message: UserFacingMessage?) -> CGSize {
        CGSize(width: 144, height: 48)
    }

    nonisolated static func showsWaveform(state: VoiceSessionState, message: UserFacingMessage?) -> Bool {
        message == nil && (state == .preparing || state == .connecting || state == .recording)
    }

    private var showsWaveform: Bool { Self.showsWaveform(state: state, message: message) }
    /// Live panel: rendered from the presentation's frozen content (single
    /// writer: the overlay controller). Standalone fixtures have no external
    /// writer and derive from their own props.
    private var effectiveNotice: VoiceCapsulePresentation.Notice {
        usesExternalPresentation
            ? presentation.snapshot.notice
            : VoiceCapsulePresentation.notice(state: state, message: message)
    }
    private var isFailure: Bool {
        if case .failure = effectiveNotice { return true }
        return false
    }
    private var tint: Color { isFailure ? Color(hex: 0xFF3B30) : Color(hex: 0x00FF32) }
    private var clipboardMessage: UserFacingMessage? {
        usesExternalPresentation ? presentation.snapshot.completionMessage : message
    }
    private var title: String {
        if presentation.snapshot.mode == .clipboard, let clipboardMessage { return L10n.resolve(clipboardMessage) }
        if case .failure(let message) = effectiveNotice {
            return message.map { L10n.resolve($0) } ?? L10n.RecordingOverlay.tryAgain
        }
        if let message { return L10n.resolve(message) }
        switch state {
        case .preparing, .connecting, .recording: return L10n.RecordingOverlay.recording
        case .finalizing: return L10n.RecordingOverlay.thinking
        case .failed: return L10n.RecordingOverlay.tryAgain
        case .idle: return ""
        }
    }

    private var mode: VoiceCapsulePresentation.Mode {
        VoiceCapsulePresentation.mode(state: state, message: message)
    }

    var body: some View {
        let displayedMode = presentation.snapshot.mode
        let inputNotice = VoiceCapsulePresentation.notice(state: state, message: message)
        return TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || displayedMode == .capture || displayedMode == .notice)) { timeline in
            let frame = presentation.frame(at: timeline.date)
            let clipboard = displayedMode == .clipboard
            let clipboardWidth: CGFloat = clipboardMessage?.key == "voice.outcome.copiedPolishFailed" ? 300 : 260
            let width = clipboard ? frame.width + (clipboardWidth - frame.width) * RecordingOverlayMotion.cubicEase(frame.collapse) : frame.width
            ZStack {
                if displayedMode == .capture {
                    RecordingSlashBeams(samples: samples, reduceMotion: reduceMotion)
                } else if displayedMode == .processing || displayedMode == .delivered || clipboard {
                    ring(frame: frame)
                    if clipboard {
                        clipboardContent.opacity(frame.collapse)
                    } else {
                    CapsuleCompletionCheck()
                        .trim(from: 0, to: RecordingOverlayMotion.checkEase(frame.check))
                        .stroke(Color(hex: 0xEDF4F0), style: StrokeStyle(lineWidth: 2.8 * 23 / 20 * Self.referenceScale,
                                                                      lineCap: .round, lineJoin: .round))
                        .frame(width: 23 * Self.referenceScale, height: 23 * Self.referenceScale)
                        .opacity(frame.collapse == 1 ? 1 : 0)
                    }
                } else if isFailure {
                    Text(title)
                        .font(Typography.geist(size: 14 * Self.referenceScale, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .fixedSize()
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 36 * Self.referenceScale)
                        .overlay(alignment: .leading) {
                            Image(systemName: "exclamationmark")
                                .font(.system(size: 13 * Self.referenceScale, weight: .semibold))
                                .foregroundStyle(tint)
                                .padding(.leading, 18 * Self.referenceScale)
                        }
                } else {
                    HStack(spacing: 9 * Self.referenceScale) {
                        Image(systemName: isFailure ? "exclamationmark" : "info")
                            .font(.system(size: 13 * Self.referenceScale, weight: .semibold))
                            .foregroundStyle(isFailure ? tint : Color(hex: 0x72FF47))
                        Text(title).font(Typography.geist(size: 14 * Self.referenceScale, weight: .medium))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: isFailure, vertical: isFailure)
                            .foregroundStyle(Color.white.opacity(0.92))
                    }.padding(.horizontal, 18 * Self.referenceScale)
                }
            }
            .frame(width: isFailure ? nil : width, height: 48)
            .frame(minWidth: isFailure ? 144 : nil)
            .background {
                if clipboard {
                    Capsule(style: .circular).fill(Theme.Colors.window)
                } else {
                    Capsule(style: .circular).fill(LinearGradient(
                        stops: [.init(color: Color(hex: 0x263035), location: 0),
                                .init(color: Color(hex: 0x111919), location: 0.55),
                                .init(color: Color(hex: 0x090E0C), location: 1)],
                        startPoint: UnitPoint(x: 0, y: 0.23), endPoint: UnitPoint(x: 1, y: 0.77)
                    ))
                }
            }
            .clipShape(Capsule(style: .circular))
            .overlay {
                Capsule(style: .circular).strokeBorder(
                    clipboard ? Theme.Colors.nightBorder : tint.opacity(isFailure ? 0.35 : 1),
                    lineWidth: clipboard ? 1 : 2 * Self.referenceScale
                )
            }
            .background { if !clipboard { glow(frame: frame) } }
            .frame(width: isFailure ? nil : (clipboard ? clipboardWidth : 144), height: 48)
        }
        .onAppear { synchronizePresentation(mode: mode, reduceMotion: reduceMotion) }
        .onChange(of: mode) { newMode in synchronizePresentation(mode: newMode, reduceMotion: reduceMotion) }
        .onChange(of: inputNotice) { _ in synchronizePresentation(mode: mode, reduceMotion: reduceMotion) }
        .onChange(of: reduceMotion) { reduced in synchronizePresentation(mode: mode, reduceMotion: reduced) }
        .help(showsWaveform ? L10n.RecordingOverlay.captureHint : title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .debugUIHotReloadable()
    }

    private var clipboardContent: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard")
                .font(Typography.Compact.icon())
                .frame(width: 20, height: 20)
                .foregroundStyle(Theme.Colors.logoAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Typography.Compact.body())
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(L10n.RecordingOverlay.pastePrefix)
                    Text("Command + V")
                        .font(Typography.Compact.micro())
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(Theme.Colors.controlTint, in: RoundedRectangle(cornerRadius: Theme.Radius.badge))
                        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.badge).strokeBorder(Theme.Colors.nightBorder, lineWidth: 0.5) }
                    Text(L10n.RecordingOverlay.pasteSuffix)
                }
                .font(Typography.Compact.caption())
                .foregroundStyle(Theme.Colors.textSecondary)
            }
        }
        .padding(.horizontal, 18)
        .fixedSize()
    }

    private func synchronizePresentation(mode: VoiceCapsulePresentation.Mode, reduceMotion: Bool) {
        // The live panel has one writer: RecordingOverlayController. A retained
        // view callback must not overwrite its newer processing/delivery phase.
        guard !usesExternalPresentation else { return }
        presentation.update(
            mode: mode,
            notice: VoiceCapsulePresentation.notice(state: state, message: message),
            completionMessage: message,
            samples: samples,
            reduceMotion: reduceMotion
        )
    }

    /// CSS box shadows are three independent layers, including their spread.
    /// Keep them inside a fixed panel canvas while the capsule contracts.
    private func glow(frame: VoiceCapsulePresentation.Frame) -> some View {
        let q = RecordingOverlayMotion.cubicEase(frame.formation)
        let spread = (8 + 7 * q) * Self.referenceScale
        let opacity = 0.58 - 0.16 * q
        let shadows: [(blur: CGFloat, spread: CGFloat, opacity: Double)] =
            presentation.snapshot.mode == .capture || presentation.snapshot.mode == .notice ? [
                (8 * Self.referenceScale, Self.referenceScale, 144.0 / 255),
                (22 * Self.referenceScale, 5 * Self.referenceScale, 84.0 / 255),
                (38 * Self.referenceScale, 10 * Self.referenceScale, 43.0 / 255)
            ] : [
                (spread, Self.referenceScale, opacity),
                (spread * 2.7, spread * 0.6, opacity * 0.55),
                (spread * 4.7, spread * 1.25, opacity * 0.27)
            ]
        return ZStack {
            if !isFailure {
                ForEach(0..<shadows.count, id: \.self) { index in
                    let shadow = shadows[index]
                    Capsule(style: .circular).fill(tint.opacity(shadow.opacity))
                        .frame(width: frame.width + 2 * shadow.spread, height: 48 + 2 * shadow.spread)
                        .blur(radius: shadow.blur / 2)
                }
            }
        }
        .frame(width: 240, height: 144)
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ring(frame: VoiceCapsulePresentation.Frame) -> some View {
        Canvas { context, size in
            for index in 0..<9 {
                let length = presentation.snapshot.beams.count == 9
                    ? presentation.snapshot.beams[index] : RecordingOverlayMotion.beamLength(index: index, samples: [])
                let vertices = RecordingOverlayMotion.ringVertices(index: index, length: length,
                    formation: frame.formation, spin: frame.spin, collapse: frame.collapse)
                var path = Path()
                path.addLines(vertices.map { CGPoint(x: $0.x + size.width / 2, y: $0.y + size.height / 2) })
                path.closeSubpath()
                context.opacity = 1 - RecordingOverlayMotion.cubicEase(frame.collapse)
                context.fill(path, with: .color(Color(hex: 0x72FF47)))
            }
        }
        .accessibilityHidden(true)
    }
}

private struct CapsuleCompletionCheck: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.width * 3.5 / 20, y: rect.height * 10 / 20))
        path.addLine(to: CGPoint(x: rect.width * 7.7 / 20, y: rect.height * 14.1 / 20))
        path.addLine(to: CGPoint(x: rect.width * 16.5 / 20, y: rect.height * 5.5 / 20))
        return path
    }
}
