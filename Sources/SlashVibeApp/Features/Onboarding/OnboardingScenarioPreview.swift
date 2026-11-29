import SlashVibeDeviceProtocols
import SwiftUI

/// Cropped, recognizable app surfaces, like the competitor input demonstrations.
/// These examples are local presentation, never microphone input or submission.
struct OnboardingScenarioPreview: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let index: Int
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: DemoPhase = .ready

    private enum DemoPhase: Equatable {
        case ready, recording, revealing(Int), complete
    }
    private let ink = Color(hex: 0x202124)
    private let muted = Color(hex: 0x70757A)
    private var demoText: String {
        switch index {
        case 0: OnboardingMockCopy.mailBody
        case 1: OnboardingMockCopy.docBody
        default: OnboardingMockCopy.slackReply
        }
    }
    private var visibleText: String {
        switch phase {
        case .ready, .recording: ""
        case .revealing(let count): String(demoText.prefix(count))
        case .complete: demoText
        }
    }
    private var demoIdentity: String {
        "\(index)-\(locale.identifier)-\(reduceMotion)-\(scenePhase == .active)"
    }
    private var contextDescription: String {
        switch index {
        case 0: OnboardingCopy.emailText
        case 1: OnboardingCopy.documentText
        default: OnboardingCopy.chatText
        }
    }

    var body: some View {
        Group {
            VStack(spacing: 0) {
                Group {
                    switch index {
                    case 0: gmail
                    case 1: docs
                    default: slack
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: OnboardingMockLayout.scenarioWindowHeight)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                demoCaption
            }
            .frame(height: OnboardingMockLayout.scenarioWindowHeight + OnboardingMockLayout.footerHeight)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(OnboardingMockCopy.example + ". " + contextDescription)
            .accessibilityValue(demoText)
            .task(id: demoIdentity) { await playDemonstration() }
        }.debugUIHotReloadable()
    }

    private var demoCaption: some View {
        HStack(spacing: 7) {
            Image(systemName: phase == .recording ? "mic.fill" : "play.rectangle")
                .foregroundStyle(phase == .recording ? Theme.Colors.accentGreen : .white.opacity(0.6))
                .frame(width: 16)
            Text(OnboardingMockCopy.example)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.65))
        .frame(height: OnboardingMockLayout.footerHeight)
    }

    private var gmail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image("NightGmail").resizable().scaledToFit().frame(width: 20, height: 18)
                Text("Gmail").font(.system(size: 14, weight: .medium))
                Text(OnboardingMockCopy.newMessage).font(.system(size: 11)).foregroundStyle(muted)
                Spacer(minLength: 8)
                symbol("minus"); symbol("xmark")
            }.padding(.horizontal, 16).frame(height: 36).background(Color(hex: 0xF2F6FC))
            field(OnboardingMockCopy.to, "team@example.com")
            field(OnboardingMockCopy.subject, OnboardingMockCopy.mailSubject)
            revealedText(color: ink, cursor: Color(hex: 0x0B57D0))
                .padding(.horizontal, 16).padding(.top, 12)
                .frame(maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 16) {
                Text(OnboardingMockCopy.send).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 20).frame(height: 28)
                    .background(Color(hex: 0x0B57D0), in: Capsule())
                symbol("underline"); symbol("paperclip"); symbol("link")
                Spacer(minLength: 0); symbol("trash")
            }.foregroundStyle(muted).padding(.horizontal, 16).padding(.bottom, 12)
        }
        .foregroundStyle(ink).background(.white).environment(\.colorScheme, .light)
    }

    private var docs: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image("SourceGoogleDocs").resizable().scaledToFit().frame(width: 22, height: 26)
                Text(OnboardingMockCopy.documentTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                Label(OnboardingMockCopy.share, systemImage: "lock").font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 12).frame(height: 26)
                    .background(Color(hex: 0xC2E7FF), in: Capsule())
            }.padding(.horizontal, 14).frame(height: 42)
            HStack(spacing: 14) {
                symbol("arrow.uturn.backward")
                Text(OnboardingMockCopy.normalText).lineLimit(1)
                symbol("chevron.down")
                Text("Arial"); symbol("chevron.down")
                Text("11").padding(.horizontal, 6).padding(.vertical, 2).background(.white, in: RoundedRectangle(cornerRadius: 3))
                symbol("bold"); symbol("italic")
                Spacer(minLength: 0)
            }.font(.system(size: 10)).foregroundStyle(muted)
                .padding(.horizontal, 14).frame(height: 28)
                .background(Color(hex: 0xEDF2FA), in: Capsule()).padding(.horizontal, 10)
            VStack(alignment: .leading, spacing: 12) {
                Text(OnboardingMockCopy.docHeading).font(.system(size: 19, weight: .medium))
                revealedText(color: ink, cursor: Color(hex: 0x1A73E8))
                Spacer(minLength: 0)
            }.padding(.horizontal, 28).padding(.top, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.white).padding(.horizontal, 24).padding(.top, 10)
        }
        .foregroundStyle(ink).background(Color(hex: 0xF8FAFD)).environment(\.colorScheme, .light)
    }

    private var slack: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image("OnboardingSlack").resizable().scaledToFit().frame(width: 22, height: 22)
                Text("Slack").font(.system(size: 14, weight: .semibold))
                Text("# product").font(.system(size: 11)).foregroundStyle(muted)
                Spacer(minLength: 8)
                symbol("headphones")
            }.padding(.horizontal, 16).frame(height: 38).background(Color(hex: 0xF5F5F5))
            HStack(alignment: .top, spacing: 10) {
                Text("M").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Color(hex: 0xC28F74), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Maya").font(.system(size: 12, weight: .semibold))
                        Text("10:24").font(.system(size: 10)).foregroundStyle(muted)
                    }
                    Text(OnboardingMockCopy.slackBody).font(.system(size: 12)).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 16).padding(.vertical, 14)
            VStack(alignment: .leading, spacing: 10) {
                revealedText(color: ink, cursor: Color(hex: 0x611F69))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack(spacing: 14) {
                    symbol("plus"); symbol("face.smiling"); Text("@").font(.system(size: 12))
                    Spacer(minLength: 0)
                    symbol("paperplane.fill").foregroundStyle(visibleText.isEmpty ? muted : Color(hex: 0x007A5A))
                }.foregroundStyle(muted)
            }.padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(hex: 0xDADCE0), lineWidth: 0.7))
                .padding(.horizontal, 16).padding(.bottom, 14)
        }
        .foregroundStyle(ink).background(.white).environment(\.colorScheme, .light)
    }

    /// Reserve the complete text footprint throughout the reveal animation.
    private func revealedText(color: Color, cursor: Color) -> some View {
        Text(demoText + " |")
            .foregroundStyle(.clear)
            .overlay(alignment: .topLeading) {
                (Text(visibleText).foregroundColor(color) + Text("▏").foregroundColor(cursor))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 13)).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor private func playDemonstration() async {
        guard !reduceMotion, scenePhase == .active else {
            phase = .complete
            return
        }
        phase = .ready
        do {
            try await Task.sleep(for: .milliseconds(650))
            try Task.checkCancellation()
            phase = .recording
            try await Task.sleep(for: .milliseconds(1700))
            let count = demoText.count
            for step in 1...24 {
                try Task.checkCancellation()
                phase = .revealing(max(1, count * step / 24))
                try await Task.sleep(for: .milliseconds(65))
            }
            try Task.checkCancellation()
            phase = .complete
        } catch {
            // SwiftUI cancels this task when the example/language changes or disappears.
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 11)).accessibilityHidden(true)
    }
    private func field(_ title: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(title).foregroundStyle(muted)
                Text(value)
                Spacer(minLength: 0)
            }.font(.system(size: 11)).frame(height: 26)
            Rectangle().fill(Color(hex: 0xE8EAED)).frame(height: 0.5)
        }.padding(.horizontal, 16)
    }
}
