import SwiftUI

/// Codex window chrome around a persistent native practice composer.
struct OnboardingCodexPreview<Composer: View>: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let conversationTitle: String
    let recording: Bool
    let processing: Bool
    @ViewBuilder let composer: Composer

    private let ink = Color(hex: 0x202123)
    private let muted = Color(hex: 0x85888B)

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 12)
            VStack(spacing: 4) {
                composer.frame(height: 62)
                HStack(spacing: 14) {
                    symbol("plus", 14)
                    HStack(spacing: 6) {
                        symbol("hand.raised", 13)
                        Text(OnboardingCopy.mockApproval).font(.system(size: 10))
                    }
                    Spacer(minLength: 8)
                    ZStack {
                        if processing {
                            ProgressView().controlSize(.mini).tint(ink)
                        } else if recording {
                            Image("OnboardingHardwareDictate").resizable().scaledToFit()
                                .frame(width: 16, height: 16)
                        }
                    }
                    .frame(width: 18, height: 20)
                    .accessibilityLabel(processing ? CreatorCopy.voiceProcessing : OnboardingCopy.recording)
                    .accessibilityHidden(!recording && !processing)
                    symbol("chevron.down", 9)
                    symbol("mic", 14)
                    symbol("waveform", 13).foregroundStyle(.white)
                        .frame(width: 26, height: 26).background(ink, in: Circle())
                }
                .foregroundStyle(muted).padding(.horizontal, 14)
            }
            .padding(.top, 4).padding(.bottom, 10)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(hex: 0xE6E6E6), lineWidth: 1))
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .foregroundStyle(ink)
        .frame(height: OnboardingMockLayout.windowHeight)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .environment(\.colorScheme, .light)
        .debugUIHotReloadable()
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach([UInt32(0xFF5F57), 0xFEBC2E, 0x28C840], id: \.self) { color in
                    Circle().fill(Color(hex: color)).frame(width: 8, height: 8)
                }
            }.accessibilityHidden(true)
            symbol("sidebar.left", 12).foregroundStyle(muted)
            symbol("square.and.pencil", 12).foregroundStyle(muted)
            symbol("folder", 12).foregroundStyle(muted)
            Text(conversationTitle).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            symbol("ellipsis", 12).foregroundStyle(muted)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                symbol("square.and.arrow.up", 12)
                Text(OnboardingCopy.mockShare).font(.system(size: 10))
            }
            symbol("sidebar.right", 12).foregroundStyle(muted)
        }
        .padding(.horizontal, 12).frame(height: 34)
        .overlay(alignment: .bottom) { Color(hex: 0xF0F0F0).frame(height: 1) }
    }

    private func symbol(_ name: String, _ size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .regular))
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}
