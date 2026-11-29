import AppKit
import SlashVibeDomain

@MainActor
enum SourceApplicationNames {
    static let browsers: [String: String] = [
        "com.google.chrome": "Google Chrome", "com.apple.safari": "Safari",
        "com.brave.browser": "Brave", "company.thebrowser.browser": "Arc",
        "com.microsoft.edgemac": "Microsoft Edge", "org.mozilla.firefox": "Firefox",
        "com.operasoftware.opera": "Opera",
    ]

    static func displayName(
        for source: DictationSourceContext,
        installedName: @MainActor (String) -> String? = nativeApplicationName
    ) -> String {
        let saved = source.appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let saved, !saved.isEmpty,
           saved.caseInsensitiveCompare(source.bundleIdentifier) != .orderedSame {
            if let browser = browsers[source.bundleIdentifier.lowercased()],
               saved.caseInsensitiveCompare(browser) != .orderedSame {
                return "\(shortWebsiteName(saved)) · \(browser)"
            }
            return saved
        }
        return installedName(source.bundleIdentifier) ?? source.bundleIdentifier
    }

    /// Recognized product names stay intact; host-only fallback labels omit the domain suffix.
    static func shortWebsiteName(_ name: String) -> String {
        guard !name.contains(" "), name.contains("."),
              let host = URL(string: "https://" + name)?.host,
              host == name.lowercased() else { return name }
        var labels = host.split(separator: ".").map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.count > 1 else { return name }
        // Keep a meaningful site label for common country-code suffixes.
        let countrySuffix = labels.last!.count == 2
            && ["co", "com", "org", "net", "ac", "gov"].contains(labels[labels.count - 2])
        let index = labels.count - (countrySuffix ? 3 : 2)
        return index >= 0 ? labels[index] : labels[0]
    }

    private static var cache: [String: String] = [:]

    private static func nativeApplicationName(bundleIdentifier: String) -> String? {
        if let cached = cache[bundleIdentifier] { return cached }
        let name: String?
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first {
            name = running.localizedName
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
                  let bundle = Bundle(url: url) {
            name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
        } else {
            name = nil
        }
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        cache[bundleIdentifier] = name
        return name
    }
}
