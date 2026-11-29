#if DEBUG
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

/// Isolated presentation fixtures. Does not start capture, send audio or persist records.
struct VoiceCapsulePreviewView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(verbatim: "Voice capsule · isolated UI fixtures")
                .font(Typography.spaceGrotesk(size: 24, weight: .medium))
            row("Silence", state: .recording)
            row("Quiet speech · RMS 0.003", state: .recording, level: 0.03)
            row("Speech · RMS 0.03", state: .recording, level: 0.3)
            row("Connecting", state: .connecting)
            row("Processing speech", state: .finalizing)
            row("Delivered", state: .idle, key: "voice.outcome.pasted")
            row("Copied", state: .idle, key: "voice.outcome.copied")
            row("Copied · polish failed", state: .idle, key: "voice.outcome.copiedPolishFailed")
            row("Audio hint", state: .recording, key: "voice.hint.audioIdle")
            row("Failure", state: .failed, key: "voice.error.internal")
        }
        .padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x101010))
    }

    private func row(_ label: String, state: VoiceSessionState, level: Double = 0, key: String? = nil) -> some View {
        HStack(spacing: 32) {
            Text(verbatim: label).font(Typography.geist(size: 14, weight: .regular)).foregroundStyle(.secondary).frame(width: 260, alignment: .leading)
            VoiceCapsule(state: state, samples: [AudioLevelSample(level: level, peak: level)],
                         message: key.map { UserFacingMessage(key: $0) })
                .frame(width: 350, alignment: .leading)
        }
    }
}
#endif
