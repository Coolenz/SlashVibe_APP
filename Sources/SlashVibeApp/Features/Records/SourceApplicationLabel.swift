import AppKit
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI
import UniformTypeIdentifiers

extension DictationSourceContext {
    @MainActor var sourceFilterID: String { bundleIdentifier + "::" + (appName ?? sourceDisplayName) }
    @MainActor var sourceDisplayName: String { SourceApplicationNames.displayName(for: self) }
    var sceneDisplayName: String {
        switch scene {
        case .ai: L10n.AppVoice.voiceSceneNameAi
        case .email: L10n.AppVoice.voiceSceneNameEmail
        case .workIm: L10n.AppVoice.voiceSceneNameWorkIm
        case .personalChat: L10n.AppVoice.voiceSceneNamePersonalChat
        case .other: L10n.AppVoice.voiceSceneNameOther
        }
    }
}

struct SourceApplicationLabel: View {
    let source: DictationSourceContext?
    var showsScene = true
    var iconSize: CGFloat = 16

    var body: some View {
        if let source {
            HStack(spacing: Theme.Spacing.sm) {
                SourceApplicationIcon(source: source, size: iconSize)
                Text(source.sourceDisplayName).lineLimit(1)
                if showsScene {
                    Text("·").foregroundStyle(Theme.Colors.textMuted)
                    Text(source.sceneDisplayName).lineLimit(1).foregroundStyle(Theme.Colors.textMuted)
                }
            }
        }
    }
}

/// No tinting and no redrawing: native apps use the local icon, and recognized Google web pages use the official SVG.
struct SourceApplicationIcon: View {
    let source: DictationSourceContext?
    var size: CGFloat = 16
    @State private var websiteImage: NSImage?
    @State private var loadedHost: String?

    private var websiteHost: String? {
        guard let source, SourceApplicationNames.browsers[source.bundleIdentifier.lowercased()] != nil,
              let name = source.appName, name.contains("."), !name.contains(" "),
              let url = URL(string: "https://" + name), url.host == name.lowercased() else { return nil }
        return name.lowercased()
    }

    var body: some View {
        Group {
            if let image = SourceApplicationIcons.image(for: source)
                ?? (loadedHost == websiteHost ? websiteImage : nil) {
                Image(nsImage: image)
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size).accessibilityHidden(true)
            }
        }
        .task(id: websiteHost) {
            websiteImage = nil
            loadedHost = nil
            guard let host = websiteHost else { return }
            let data = await WebsiteFavicon.load(host: host)
            guard !Task.isCancelled else { return }
            websiteImage = data.flatMap(NSImage.init(data:))
            loadedHost = host
        }
    }
}

@MainActor
private enum SourceApplicationIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    private static let googleAssets = [
        "Gmail": "SourceGoogleGmail", "Google Docs": "SourceGoogleDocs", "Google Sheets": "SourceGoogleSheets",
        "Google Slides": "SourceGoogleSlides", "Google Drive": "SourceGoogleDrive", "Google Calendar": "SourceGoogleCalendar",
        "Google Meet": "SourceGoogleMeet", "Google Chat": "SourceGoogleChat", "Google Forms": "SourceGoogleForms",
        "Google Keep": "SourceGoogleKeep", "Google Gemini": "SourceGoogleGemini",
    ]

    static func image(for source: DictationSourceContext?) -> NSImage? {
        guard let source else { return nil }
        let isBrowser = SourceApplicationNames.browsers[source.bundleIdentifier.lowercased()] != nil
        let asset = isBrowser ? source.appName.flatMap { googleAssets[$0] } : nil
        // A website must never borrow the browser icon. Without its own asset, show text only.
        if isBrowser, let name = source.appName,
           name.caseInsensitiveCompare(SourceApplicationNames.browsers[source.bundleIdentifier.lowercased()]!) != .orderedSame,
           asset == nil { return nil }
        let key = (asset.map { "asset:" + $0 } ?? "app:" + source.bundleIdentifier) as NSString
        if let image = cache.object(forKey: key) { return image }
        let image: NSImage
        if let asset {
            guard let official = NSImage(named: NSImage.Name(asset)) else {
                preconditionFailure("Missing official source icon: \(asset)")
            }
            image = official
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }

}
