import AppKit
import Combine
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI
import WebKit

/// Plugin page (manifest `page`). The page header (name, plugin management entry) is drawn by the app; the content is a web page in the plugin directory, shown with
/// WKWebView. The app injects color variables and fonts into the web page and relays messages between the web page and the plugin process
/// (web page `window.slashvibe.post` → plugin `page.onMessage`; plugin `page.post` → web page `onMessage`).
/// When the plugin is not running the web page is not loaded and a start entry is shown (plugins start automatically with the app; seeing this here means it was stopped manually or failed to start).
struct PluginPageHost: View {
    let status: DevicePluginStatus
    let coordinator: DevicePluginCoordinator
    let onManage: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @StateObject private var bridge = PluginPageBridge()
    @State private var headerHeight: CGFloat = 0

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        // The web page fills the whole main area: a right-side drawer in the web page must run from the top of the window to the bottom, covering the page header.
        // The page header is still drawn by the app; the web content yields the header and left/right margins according to the injected `--sv-inset-*`. When the drawer is open the web page is lifted above the page header.
        ZStack(alignment: .topLeading) {
            content
                .zIndex(bridge.overlayOpen ? 1 : 0)
            PageContainer(top: Theme.Layout.pageTop + Theme.Layout.pageTitleOffset, bottom: 0) {
                header
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: PluginHeaderHeight.self, value: proxy.size.height)
                    })
            }
            .allowsHitTesting(!bridge.overlayOpen)
        }
        .onPreferenceChange(PluginHeaderHeight.self) { headerHeight = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Colors.mainBackground)
        .onAppear {
            bridge.onPagePost = { [coordinator, id = status.manifest.id] value in
                Task { await coordinator.sendPageMessage(value, to: id) }
            }
        }
        .onChange(of: status.process) { phase in
            // When the plugin connects later than the web page, make the web page request the data again; the only phase that is handshaken and ready is running.
            if phase == .running { bridge.send(["type": "host.pluginReady"]) }
        }
        .onChange(of: status.isRunning) { running in
            // When the plugin stops the web page is unloaded; on the next start it is loaded again, with load state and pending messages starting from scratch.
            if !running { bridge.reset() }
        }
        .task(id: status.manifest.id) {
            let id = status.manifest.id
            for await post in await coordinator.makePagePostStream() where post.pluginID == id {
                bridge.send(PluginValueBridge.object(from: post.data))
            }
        }
        .id(status.manifest.id)
    }

    /// Top edge of the web content (design mock CSS pixels): page top margin + meta info row yielded by the title + page header + spacing 24.
    private var contentInsetTop: CGFloat {
        (Theme.Layout.pageTop + Theme.Layout.pageTitleOffset + headerHeight) / Theme.Layout.nightScale + 24
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: Theme.Spacing.md) {
            Text(status.manifest.page?.title ?? status.manifest.displayName)
                .font(Typography.pageTitle())
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(height: nightScaled(40), alignment: .bottomLeading)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            SVOverlayButton(title: AppCopy.managePlugins, kind: .page, icon: "V2Settings", action: onManage)
        }
    }

    @ViewBuilder private var content: some View {
        if !status.isRunning {
            notRunning
        } else if case .failed(let message) = bridge.phase {
            VStack(spacing: Theme.Spacing.md) {
                Text(message).font(Typography.body()).foregroundStyle(Theme.Colors.textMuted)
                SVOverlayButton(title: AppCopy.retry) { bridge.reload() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let url = status.pageURL, let root = status.directory {
            PluginWebView(bridge: bridge, page: PluginWebPage(indexURL: url, readAccessURL: root),
                          theme: PluginPageTheme(isDark: colorScheme == .dark, languageCode: locale.identifier,
                                                 insetTop: contentInsetTop))
                .opacity(bridge.phase == .ready ? 1 : 0)
                .overlay {
                    if bridge.phase == .loading {
                        PluginPageSkeleton()
                            .padding(.horizontal, Theme.Layout.mainContentPadding)
                            .padding(.top, contentInsetTop * Theme.Layout.nightScale)
                    }
                }
        } else {
            Text(AppCopy.pluginPageFailed).font(Typography.body())
                .foregroundStyle(Theme.Colors.textMuted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The plugin is not running: say so clearly and give a start entry; when it cannot start (missing Node, etc.) state the reason and guide to plugin management.
    private var notRunning: some View {
        VStack(spacing: Theme.Spacing.md) {
            PluginIcon(status: status, size: nightScaled(22)).foregroundStyle(Theme.Colors.textMuted)
            Text(AppCopy.pluginNotRunningTitle(status.manifest.displayName))
                .font(Typography.sectionTitle()).foregroundStyle(Theme.Colors.textPrimary)
                .padding(.top, Theme.Spacing.xs)
            Text(status.engineIssue == nil ? AppCopy.pluginNotRunningHint : AppCopy.pluginCannotStartHint)
                .font(Typography.body()).foregroundStyle(Theme.Colors.textMuted)
                .multilineTextAlignment(.center).frame(maxWidth: nightScaled(440))
            HStack(spacing: Theme.Spacing.sm) {
                SVOverlayButton(title: AppCopy.pluginStart, kind: .primary) {
                    Task { try? await coordinator.enablePlugin(pluginID: status.manifest.id) }
                }
                SVOverlayButton(title: AppCopy.managePlugins, kind: .page, action: onManage)
            }
            .padding(.top, Theme.Spacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Theme.Layout.mainContentPadding)
    }
}

private struct PluginHeaderHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Placeholder bar that appears only after loading exceeds 300ms (design mock "Page states · Loading").
private struct PluginPageSkeleton: View {
    @State private var visible = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Theme.Colors.dashboardCardFill).frame(height: nightScaled(82))
            RoundedRectangle(cornerRadius: Theme.Radius.control).fill(Theme.Colors.nightControl).frame(width: nightScaled(260), height: 28)
            RoundedRectangle(cornerRadius: Theme.Radius.control).fill(Theme.Colors.cardFill).frame(height: nightScaled(220))
        }
        .opacity(visible ? 1 : 0)
        .task { try? await Task.sleep(for: .milliseconds(300)); visible = true }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Plugin web page location: the entry file and the read-only permission root (the plugin directory).
struct PluginWebPage: Equatable {
    let indexURL: URL
    let readAccessURL: URL
}

struct PluginPageTheme: Equatable {
    let isDark: Bool
    let languageCode: String
    /// Top edge of the web content, in design mock CSS pixels (the web page is written at 1440 width). The left and right margins are fixed at 48, the design mock's main area margin.
    var insetTop: CGFloat = 0

    /// Same names as the design mock CSS variables, which plugin web pages use directly, e.g. `var(--tx)`.
    var cssVariables: [String: String] {
        let dark: [String: String] = [
            "--main": "#111111", "--card": "#151515", "--card2": "#1A1A1A", "--cardbd": "transparent", "--ctl": "#242424",
            "--bd": "#2E2E2E", "--line": "#2A2A2A", "--tx": "#FCFCFB", "--tx2": "#E8EEF1", "--mut": "#8E8E8E",
            "--acc": "#72FF47", "--brand": "#72FF47", "--accfill": "#72FF47", "--onacc": "#111111",
            "--sel": "rgba(255,255,255,.08)", "--hover": "rgba(255,255,255,.08)", "--pop": "#222222",
            "--popbd": "rgba(255,255,255,.08)", "--popline": "rgba(255,255,255,.08)",
            "--shadow": "0 16px 40px rgba(0,0,0,.55)", "--scrim": "rgba(0,0,0,.55)", "--warn": "#FEE62A", "--err": "#FF5473", "--meet": "#4EAFFF",
        ]
        let light: [String: String] = [
            "--main": "#F8F8F6", "--card": "#FFFFFF", "--card2": "#FFFFFF", "--cardbd": "#E6E6E2", "--ctl": "#ECECE8",
            "--bd": "#DADAD5", "--line": "#E3E3DF", "--tx": "#151515", "--tx2": "#2B2B2B", "--mut": "#6B6B6B",
            "--acc": "#111111", "--brand": "#3CC700", "--accfill": "#72FF47", "--onacc": "#111111",
            "--sel": "#72FF47", "--hover": "rgba(0,0,0,.06)", "--pop": "#FFFFFF", "--popbd": "#E3E3DF",
            "--popline": "#ECECE8", "--shadow": "0 16px 40px rgba(0,0,0,.14)", "--scrim": "rgba(17,17,17,.32)", "--warn": "#8A6D00", "--err": "#C8143A",
            "--meet": "#1E6FB8",
        ]
        return isDark ? dark : light
    }

    /// The app's bundled fonts are injected as data URLs: a plugin web page only gets read permission for its own package directory.
    @MainActor static let fontFaces: String = {
        guard let fonts = Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true) else { return "" }
        let faces: [(String, String, Int)] = [
            ("Geist", "Geist-Regular.ttf", 400), ("Geist", "Geist-Medium.ttf", 500),
            ("Space Grotesk", "SpaceGrotesk-Regular.ttf", 400), ("Space Grotesk", "SpaceGrotesk-Medium.ttf", 500),
        ]
        return faces.compactMap { family, file, weight -> String? in
            guard let data = FileManager.default.contents(atPath: fonts.appendingPathComponent(file).path) else { return nil }
            return "@font-face{font-family:'\(family)';src:url(data:font/ttf;base64,\(data.base64EncodedString()));font-weight:\(weight)}"
        }.joined()
    }()

    func injectionScript(fontFaces: String) -> String {
        let vars = cssVariables.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ";")
        let insets = "--sv-inset-x:48px;--sv-inset-top:\(Int(insetTop.rounded()))px;--sv-inset-bottom:32px"
        // `:root:root` is more specific than the web page's own `:root` fallback value: it is injected as the page starts loading (earlier than the page's <style>) and still takes effect.
        let css = "\(fontFaces):root:root{\(vars);\(insets);color-scheme:\(isDark ? "dark" : "light")}"
        let escaped = css.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`")
        return """
        (() => {
          let el = document.getElementById('sv-host-theme');
          if (!el) { el = document.createElement('style'); el.id = 'sv-host-theme'; }
          (document.head || document.documentElement).appendChild(el);
          el.textContent = `\(escaped)`;
          document.documentElement.dataset.theme = '\(isDark ? "dark" : "light")';
          document.documentElement.lang = '\(languageCode.hasPrefix("zh") ? "zh" : "en")';
        })();
        """
    }
}

/// Channel between the host and the plugin web page: web page → host goes through `webkit.messageHandlers.slashvibe`, and host → web page calls `window.slashvibe._receive`.
@MainActor
final class PluginPageBridge: NSObject, ObservableObject, WKScriptMessageHandler {
    enum Phase: Equatable { case loading, ready, failed(String) }
    @Published fileprivate(set) var phase: Phase = .loading {
        didSet {
            switch phase {
            case .ready: flushPending()
            case .failed: pending = []
            case .loading: break
            }
        }
    }
    /// Pending queue limit: when the web page is slow to finish loading, the oldest are dropped, so it does not pile up without bound.
    private static let pendingCapacity = 256
    /// Messages received before the web page finishes loading (notifications that the plugin connected, data sent by the plugin): resent in order after loading, none lost.
    private var pending: [Any] = []
    /// The web page opened an overlay that fills the main area (right-side drawer, dialog): the web page is lifted above the page header. The web page sends `{type:'host.overlay', open}`.
    @Published fileprivate(set) var overlayOpen = false
    /// Web page → plugin process.
    var onPagePost: ((PluginValue) -> Void)?
    weak var webView: WKWebView?
    fileprivate var reloadToken = 0

    static let bootstrap = """
    (() => {
      const listeners = [];
      window.slashvibe = {
        post(msg) { window.webkit.messageHandlers.slashvibe.postMessage(msg); },
        onMessage(fn) { listeners.push(fn); },
        _receive(msg) { listeners.forEach((fn) => { try { fn(msg); } catch (e) { console.error(e); } }); }
      };
    })();
    """

    func send(_ message: Any) {
        switch phase {
        case .ready: break
        case .loading:
            if pending.count >= Self.pendingCapacity {
                pending.removeFirst()
                SlashVibeLog.log("plugin.page pending dropped reason=queue full", category: .devicePlugin, level: .warning)
            }
            pending.append(message)
            return
        case .failed:
            SlashVibeLog.log("plugin.page message dropped reason=page failed", category: .devicePlugin, level: .info)
            return
        }
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: message),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.slashvibe && window.slashvibe._receive(\(json))")
    }

    private func flushPending() {
        let messages = pending
        pending = []
        messages.forEach(send)
    }

    func reload() {
        reset()
        reloadToken += 1
    }

    /// Back to not loaded: called when the plugin stops or reloads.
    func reset() {
        pending = []
        phase = .loading
        overlayOpen = false
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController,
                                           didReceive message: WKScriptMessage) {
        // Accept messages only from the plugin's main page: an external page embedded in the web page cannot impersonate the page to send messages to the plugin.
        guard message.frameInfo.isMainFrame else {
            SlashVibeLog.log("plugin.page message dropped reason=subframe", category: .devicePlugin, level: .info)
            return
        }
        let value = PluginValueBridge.value(from: message.body)
        Task { @MainActor in
            if value["type"]?.stringValue == "host.overlay" {
                self.overlayOpen = value["open"] == .bool(true)
                return
            }
            self.onPagePost?(value)
        }
    }
}

private struct PluginWebView: NSViewRepresentable {
    @ObservedObject var bridge: PluginPageBridge
    let page: PluginWebPage
    let theme: PluginPageTheme

    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    func makeNSView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: PluginPageBridge.bootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // Colors, fonts, and UI language are injected as the document starts: the web page's first render already has the right language and colors, with no flash of defaults first.
        controller.addUserScript(WKUserScript(source: theme.injectionScript(fontFaces: PluginPageTheme.fontFaces),
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(WeakScriptHandler(bridge), name: "slashvibe")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        let webView = WKWebView(frame: .zero, configuration: configuration)
        // There is no public API for a transparent background, so use WebKit's private drawsBackground key (KVC goes through `_setDrawsBackground:`).
        // When the system removes this key, do not set it; the web page draws with its own background and does not crash.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        } else {
            SlashVibeLog.log("plugin.page transparent background unavailable", category: .devicePlugin, level: .warning)
        }
        // Plugin web pages are written in design mock 1440-wide CSS pixels; the app defaults to 1280 wide and, like the native UI, is scaled down as a whole.
        webView.pageZoom = Theme.Layout.nightScale
        webView.navigationDelegate = context.coordinator
        bridge.webView = webView
        context.coordinator.theme = theme
        context.coordinator.reloadToken = bridge.reloadToken
        webView.loadFileURL(page.indexURL, allowingReadAccessTo: page.readAccessURL)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.reloadToken != bridge.reloadToken {
            context.coordinator.reloadToken = bridge.reloadToken
            webView.loadFileURL(page.indexURL, allowingReadAccessTo: page.readAccessURL)
        }
        if context.coordinator.theme != theme {
            context.coordinator.theme = theme
            context.coordinator.applyTheme(to: webView)
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "slashvibe")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let bridge: PluginPageBridge
        var theme: PluginPageTheme?
        var reloadToken = 0
        init(bridge: PluginPageBridge) { self.bridge = bridge }

        func applyTheme(to webView: WKWebView) {
            guard let theme else { return }
            webView.evaluateJavaScript(theme.injectionScript(fontFaces: PluginPageTheme.fontFaces)) { _, _ in
                webView.evaluateJavaScript("window.slashvibe && window.slashvibe._receive({type:'host.theme'})")
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyTheme(to: webView)
            bridge.phase = .ready
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            bridge.phase = .failed(AppCopy.pluginPageFailed)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            bridge.phase = .failed(AppCopy.pluginPageFailed)
        }

        /// A plugin web page may navigate only within its own package (read permission is limited to the plugin directory). Only http/https links
        /// the user clicks in the main page are handed to the system browser; all other navigations (auto redirects, subpages, other protocols) are canceled.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            if url.isFileURL { return decisionHandler(.allow) }
            let fromMainFrame = navigationAction.sourceFrame.isMainFrame
            if navigationAction.navigationType == .linkActivated, fromMainFrame,
               let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
            } else {
                SlashVibeLog.log("plugin.page navigation blocked scheme=\(url.scheme ?? "none") mainFrame=\(fromMainFrame)",
                                 category: .devicePlugin, level: .info)
            }
            decisionHandler(.cancel)
        }
    }
}

/// WKUserContentController strongly holds the handler; relay through a weak reference to keep the page and the bridge from holding each other.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: PluginPageBridge?
    init(_ target: PluginPageBridge) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
