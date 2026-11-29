import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SwiftUI

/// Plugin icon: reads `page.icon` in the package (a generic icon if it cannot be read).
struct PluginIcon: View {
    let status: DevicePluginStatus
    var size: CGFloat = 20

    var body: some View {
        if let path = status.manifest.page?.icon, let directory = status.directory,
                  let image = NSImage(contentsOf: directory.appendingPathComponent(path)) {
            Image(nsImage: Self.template(image)).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            SVIcon(asset: "V2Grid", size: size)
        }
    }

    private static func template(_ image: NSImage) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.isTemplate = true
        return copy
    }
}
