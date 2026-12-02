import AppKit
import CoreImage
import ImageIO
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// Native drawing of the plugin device screen: component tree → 800×480 picture. The look matches the firmware's session list page (black background, #141414 rounded cards,
/// glowing dot in the left section + uppercase colored status word, Space Grotesk title, with the selected item outlined in the status color and bolded),
/// so the preview in plugin management and the session list preview in Settings › Device look like the same screen.
struct PluginDeviceScreen: View {
    let view: DevicePluginView
    let packageRoot: URL
    /// Timer components are drawn at this time; the host draws only once when it receives the component tree, and the seconds tick relies on the plugin resending every second.
    var now = Date()

    static let size = CGSize(width: 800, height: 480)

    var body: some View {
        node(view)
            .padding(30)
            .clipped()
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
    }

    private func color(_ tone: DevicePluginView.Tone) -> Color {
        switch tone {
        case .normal: Color(hex: 0xFCFCFB)
        case .accent: Color(hex: 0x72FF47)
        case .warning: Color(hex: 0xFEE62A)
        case .error: Color(hex: 0xFF5473)
        }
    }

    /// Color of the status dot and status word (same as the firmware session card); ordinary items use gray.
    private func statusColor(_ tone: DevicePluginView.Tone) -> Color {
        tone == .normal ? Color(hex: 0x8E8E8E) : color(tone)
    }

    private func node(_ view: DevicePluginView) -> AnyView {
        switch view {
        case .stack(let axis, let spacing, let children):
            let items = ForEach(Array(children.enumerated()), id: \.offset) { _, child in node(child) }
            return axis == .vertical
                ? AnyView(VStack(alignment: .leading, spacing: spacing) { items })
                : AnyView(HStack(alignment: .center, spacing: spacing) { items })
        case .text(let text, let style, let tone):
            let font: Font = switch style {
            case .title: Typography.spaceGrotesk(size: 44, weight: .medium)
            case .body: Typography.spaceGrotesk(size: 28, weight: .regular)
            case .caption: Typography.spaceGrotesk(size: 22, weight: .regular)
            }
            return AnyView(Text(text).font(font).foregroundStyle(style == .caption && tone == .normal ? Color(hex: 0x8E8E8E) : color(tone))
                .lineLimit(2))
        case .list(let items, let selected):
            return AnyView(VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    listCard(item, isSelected: index == selected)
                }
            })
        case .stat(let value, let label):
            return AnyView(HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(value).font(Typography.spaceGrotesk(size: 72, weight: .medium)).foregroundStyle(Color(hex: 0xFCFCFB))
                Text(label).font(Typography.geist(size: 24, weight: .regular)).foregroundStyle(Color(hex: 0x8E8E8E))
            })
        case .progress(let fraction, let ring):
            if ring {
                return AnyView(ZStack {
                    Circle().stroke(Color.white.opacity(0.12), lineWidth: 12)
                    Circle().trim(from: 0, to: fraction).stroke(Color(hex: 0x72FF47), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }.frame(width: 140, height: 140))
            }
            return AnyView(GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Color(hex: 0x72FF47)).frame(width: proxy.size.width * fraction)
                }
            }.frame(height: 14))
        case .timer(let until, let since, let large):
            let seconds = until.map { max(0, Int($0.timeIntervalSince(now))) } ?? since.map { max(0, Int(now.timeIntervalSince($0))) } ?? 0
            let text = String(format: "%02d:%02d", seconds / 60, seconds % 60)
            return AnyView(Text(text).font(Typography.spaceGrotesk(size: large ? 120 : 56, weight: .medium))
                .monospacedDigit().foregroundStyle(Color(hex: 0xFCFCFB)))
        case .icon(let name):
            let asset = "V2" + name.prefix(1).uppercased() + name.dropFirst()
            return AnyView(Group {
                if NSImage(named: asset) != nil {
                    Image(asset).renderingMode(.template).resizable().scaledToFit()
                } else {
                    Image(systemName: "questionmark.square.dashed").resizable().scaledToFit()
                }
            }.frame(width: 48, height: 48).foregroundStyle(Color(hex: 0xFCFCFB)))
        case .image(let path):
            let url = packageRoot.appendingPathComponent(path)
            return AnyView(Group {
                if let image = NSImage(contentsOf: url) { Image(nsImage: image).resizable().scaledToFit() }
                else { Color.white.opacity(0.08) }
            }.frame(maxWidth: 728, maxHeight: 300))
        case .hints(let hints):
            return AnyView(HStack(spacing: 28) {
                ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                    HStack(spacing: 10) {
                        Text(hint.key).font(Typography.geist(size: 18, weight: .semibold)).foregroundStyle(Color(hex: 0x111111))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Color(hex: 0x72FF47), in: RoundedRectangle(cornerRadius: 6))
                        Text(hint.label).font(Typography.geist(size: 22, weight: .regular)).foregroundStyle(Color(hex: 0xE8EEF1))
                    }
                }
            }.frame(maxHeight: .infinity, alignment: .bottom))
        case .frame(let jpeg):
            return AnyView(Group {
                if let image = NSImage(data: jpeg) { Image(nsImage: image).resizable() } else { Color.black }
            }.frame(width: Self.size.width, height: Self.size.height).padding(-36))
        }
    }
}

extension PluginDeviceScreen {
    /// One session card: height 80, corner radius 12, #141414 background; when there is a status word the left section is a darker status area.
    fileprivate func listCard(_ item: DevicePluginView.ListItem, isSelected: Bool) -> some View {
        let tone = statusColor(item.tone)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 0) {
            if let caption = item.caption {
                HStack(spacing: 14) {
                    Circle().fill(tone).frame(width: 12, height: 12)
                        .shadow(color: tone.opacity(0.9), radius: 6)
                    Text(caption.uppercased()).font(Typography.spaceGrotesk(size: 22, weight: .bold))
                        .foregroundStyle(tone)
                }
                .padding(.leading, 20)
                .frame(width: 195, height: 80, alignment: .leading)
                .background(Color(hex: 0x1B1B1B))
            }
            Text(item.title)
                .font(Typography.spaceGrotesk(size: 26, weight: isSelected ? .bold : .regular))
                .foregroundStyle(Color(hex: 0xFCFCFB))
                .padding(.horizontal, 32)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .frame(height: 80)
        .background(Color(hex: 0x141414))
        .clipShape(shape)
        .overlay {
            if isSelected {
                shape.stroke(item.tone == .normal ? color(.accent) : tone, lineWidth: 2)
                    .shadow(color: (item.tone == .normal ? color(.accent) : tone).opacity(0.6), radius: 6)
            }
        }
    }
}

/// App implementation of the component-tree device UI (`DevicePluginViewRenderer`): drawn on the main thread in an 800×480 logical landscape,
/// then pre-rotated by the display session's frame size (logical (x, y) → physical (width − y, x), the same convention as the desk-widget example),
/// and encoded into a baseline JPEG handed to the pixel-frame channel.
final class AppKitDevicePluginViewRenderer: DevicePluginViewRenderer, @unchecked Sendable {
    func renderFrame(_ view: DevicePluginView, packageRoot: URL,
                     parameters: DevicePluginDisplayParameters) async -> Data? {
        await MainActor.run {
            let renderer = ImageRenderer(content: PluginDeviceScreen(view: view, packageRoot: packageRoot))
            renderer.scale = 1
            guard let logical = renderer.cgImage else { return nil }
            let width = parameters.width, height = parameters.height
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            if width == parameters.logicalWidth {
                context.draw(logical, in: CGRect(x: 0, y: 0, width: width, height: height))
            } else {
                context.translateBy(x: CGFloat(width), y: 0)
                context.rotate(by: .pi / 2)
                context.draw(logical, in: CGRect(x: 0, y: 0, width: parameters.logicalWidth, height: parameters.logicalHeight))
            }
            guard let physical = context.makeImage() else { return nil }
            return NSBitmapImageRep(cgImage: physical).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
        }
    }
}

/// Device screen preview in plugin management: for each plugin, the frame most recently handed to the device link — the copy of
/// JPEG that passed screen display service validation, byte-for-byte identical to what is sent to the device; pixel-frame plugins and component-tree plugins share the same source.
/// Decoding is done only while someone is watching (`beginViewing` / `endViewing` called in pairs); when nobody is watching only the bytes are kept.
/// A live viewer (the simulated device window) gets every frame decoded as it arrives, like the real device; otherwise (thumbnails in plugin management)
/// decoding happens at most once every 100 ms per plugin, keeping only the latest frame in between.
@MainActor
final class PluginScreenPreviewStore: ObservableObject {
    static let shared = PluginScreenPreviewStore()

    struct Frame: Equatable {
        /// Picture in the logical landscape (800×480) orientation.
        let image: NSImage
        let receivedAt: Date
    }

    private static let decodeInterval: TimeInterval = 0.1
    private static let imageContext = CIContext()

    @Published private(set) var frames: [String: Frame] = [:]
    private var pending: [String: DevicePluginPreviewFrame] = [:]
    private var decoding: Set<String> = []
    private var viewers = 0
    private var liveViewers = 0
    private var reportedUndecodable: Set<String> = []

    func offer(_ frame: DevicePluginPreviewFrame) {
        pending[frame.pluginID] = frame
        scheduleDecode(pluginID: frame.pluginID)
    }

    func image(for pluginID: String) -> NSImage? {
        frames[pluginID]?.image
    }

    func beginViewing(live: Bool = false) {
        viewers += 1
        if live {
            liveViewers += 1
        }
        for pluginID in pending.keys {
            scheduleDecode(pluginID: pluginID)
        }
    }

    func endViewing(live: Bool = false) {
        viewers = max(0, viewers - 1)
        if live {
            liveViewers = max(0, liveViewers - 1)
        }
    }

    private func scheduleDecode(pluginID: String) {
        guard viewers > 0 else { return }
        // A live viewer and the first frame get a picture immediately; decoding is synchronous on the main actor and the upstream stream keeps only
        // the newest frame, so frames arriving during a decode collapse to the latest one. Thumbnails alone are coalesced by interval.
        if liveViewers > 0 || frames[pluginID] == nil {
            decodePending(pluginID: pluginID)
            return
        }
        guard decoding.insert(pluginID).inserted else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.decodeInterval))
            self?.decodePending(pluginID: pluginID)
        }
    }

    private func decodePending(pluginID: String) {
        decoding.remove(pluginID)
        guard viewers > 0, let frame = pending[pluginID] else { return }
        guard let image = Self.logicalImage(jpeg: frame.jpeg, parameters: frame.parameters) else {
            // The frame passed the host's marker-level validation but cannot be decoded into an image: the content error comes from the plugin's encoder, so the preview skips this frame
            // and reports it only once per plugin.
            if reportedUndecodable.insert(pluginID).inserted {
                SlashVibeLog.log("plugin.preview frame undecodable id=\(pluginID)", category: .devicePlugin, level: .error)
            }
            return
        }
        frames[pluginID] = Frame(image: image, receivedAt: Date())
    }

    /// The physical frame is the logical picture rotated 90° counter-clockwise into 480×800 (the same convention as `AppKitDevicePluginViewRenderer` and pixel-frame
    /// plugins), and the preview rotates it clockwise back to logical landscape; a session whose frame size equals the logical size is used as is.
    private static func logicalImage(
        jpeg: Data, parameters: DevicePluginDisplayParameters
    ) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let physical = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var logical = physical
        if parameters.width != parameters.logicalWidth {
            let rotated = CIImage(cgImage: physical).oriented(.right)
            guard let image = imageContext.createCGImage(rotated, from: rotated.extent) else { return nil }
            logical = image
        }
        return NSImage(cgImage: logical, size: NSSize(width: logical.width, height: logical.height))
    }
}
