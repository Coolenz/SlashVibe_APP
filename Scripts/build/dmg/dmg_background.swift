//
//  dmg_background.swift
//  Renders the SlashVibe DMG installer background (drag-to-Applications layout).
//
//  Visual language mirrors Theme.swift (Sources/SlashVibeApp/DesignSystem/):
//  shell #1C1C1C, ink #FCFCFB,
//  muted #8E8E8E, accent #00FF00 / logoAccent #71FF46.
//
//  Rendered at 2x for Retina. The PNG is the Finder *content* size — window
//  bounds in build_dmg.sh add the title bar on top.
//
//  Finder label color cannot be set. On a custom background *picture*,
//  unselected icon names are always the light-appearance ink (dark gray).
//  Tight capsules around those names will not stay aligned; the background
//  draws a 128pt-wide shelf under each icon instead (electron-builder bubble).
//  The oversized "/" uses the brand gene 69.65° from horizontal
//  (NavSlashGeometry).
//
//  Layout constants must stay in sync with Scripts/build/build_dmg.sh.
//
//  Usage:
//    swift dmg_background.swift \
//      --output <background.png> \
//      --wordmark <logo.png> \
//      [--version "0.3.1"]
//

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Design tokens (mirror Sources/SlashVibeApp/DesignSystem/Theme.swift)

enum Palette {
    static let shell = RGB(0x1C1C1C)
    static let ink = RGB(0xFCFCFB)
    static let inkMuted = RGB(0x8E8E8E)
    static let inkFaint = RGB(0x5A5A5A)
    static let accent = RGB(0x00FF00)
    static let logoAccent = RGB(0x71FF46)
}

struct RGB {
    let r, g, b: CGFloat
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }
    func cg(alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: Self.space, components: [r, g, b, alpha])!
    }
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
}

// MARK: - Layout (points, top-left origin; content 720×476, icon size 128)

enum Layout {
    static let windowWidth: CGFloat = 720
    static let windowHeight: CGFloat = 476
    static let scale: CGFloat = 2

    /// Overlay scroller thickness. Hidden files are parked past the right edge,
    /// which creates a bar along the bottom; keep the hint above it.
    static let scrollerReserve: CGFloat = 16

    static let iconSize: CGFloat = 128

    // Icon centers. Finder AppleScript `position` is the icon *center*
    // (macOS 26); build_dmg.sh must use these values verbatim.
    static let appIconCenter = CGPoint(x: 186, y: 226)
    static let appsIconCenter = CGPoint(x: 534, y: 226)

    /// Brand gene from NavSlashGeometry — acute angle vs the horizontal base.
    static let slashAngleFromHorizontalDegrees: CGFloat = 69.65
    static let slashSlantRatio: CGFloat =
        1 / CGFloat(tan(Double(slashAngleFromHorizontalDegrees) * .pi / 180))
    static let slashThickness: CGFloat = 128

    static let wordmarkHeight: CGFloat = 22
    static let wordmarkTop: CGFloat = 32
    static let wordmarkLeading: CGFloat = 36

    static let hintText = "Drag to Applications to install"
}

// MARK: - Arguments

var outputURL: URL?
var wordmarkURL: URL?
var versionText = ""

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    switch args.removeFirst() {
    case "--output":
        outputURL = URL(fileURLWithPath: args.removeFirst())
    case "--wordmark":
        wordmarkURL = URL(fileURLWithPath: args.removeFirst())
    case "--version":
        versionText = args.removeFirst()
    default:
        FileHandle.standardError.write("Unknown argument\n".data(using: .utf8)!)
        exit(1)
    }
}

guard let outputURL else {
    FileHandle.standardError.write("--output is required\n".data(using: .utf8)!)
    exit(1)
}
guard let wordmarkURL else {
    FileHandle.standardError.write("--wordmark is required\n".data(using: .utf8)!)
    exit(1)
}

// MARK: - Canvas

let pixelWidth = Int(Layout.windowWidth * Layout.scale)
let pixelHeight = Int(Layout.windowHeight * Layout.scale)
guard let ctx = CGContext(
    data: nil,
    width: pixelWidth,
    height: pixelHeight,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: RGB.space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    FileHandle.standardError.write("Failed to create bitmap context\n".data(using: .utf8)!)
    exit(1)
}

// Draw in point space; convert design (top-left) y to CG (bottom-left) y.
let W = Layout.windowWidth
let H = Layout.windowHeight
func y(_ top: CGFloat) -> CGFloat { H - top }
func rect(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
    CGRect(x: x, y: H - top - h, width: w, height: h)
}

ctx.scaleBy(x: Layout.scale, y: Layout.scale)

let systemFont = { (size: CGFloat) -> CTFont in
    guard let font = CTFontCreateUIFontForLanguage(.system, size, "zh-Hans" as CFString) else {
        FileHandle.standardError.write("System font unavailable\n".data(using: .utf8)!)
        exit(1)
    }
    return font
}

func makeLine(_ string: String, font: CTFont, color: CGColor) -> CTLine {
    let attributed = NSAttributedString(string: string, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ])
    return CTLineCreateWithAttributedString(attributed)
}

func drawLine(_ line: CTLine, x: CGFloat, textTop: CGFloat) {
    var ascent: CGFloat = 0
    _ = CTLineGetTypographicBounds(line, &ascent, nil, nil)
    ctx.textPosition = CGPoint(x: x, y: y(textTop + ascent))
    CTLineDraw(line, ctx)
}

// MARK: - Layers

// 1. Shell base
ctx.setFillColor(Palette.shell.cg())
ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

// 2. Brand slash — parallelogram at 69.65° from horizontal (same gene as
//    the wordmark "/"), oversized and clipped to the canvas.
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: H))
let slashHeight: CGFloat = 720
let slant = Layout.slashSlantRatio * slashHeight
let slashTop: CGFloat = -140
let slashBottom = slashTop + slashHeight
// Center the band on the canvas so it reads as a background "/", not a corner cut.
let slashMinX = (W / 2 - Layout.slashThickness / 2)
    - slant * (slashBottom - H / 2) / slashHeight
func slashPoint(_ x: CGFloat, _ designY: CGFloat) -> CGPoint {
    CGPoint(x: x, y: H - designY)
}
ctx.beginPath()
ctx.move(to: slashPoint(slashMinX, slashBottom))
ctx.addLine(to: slashPoint(slashMinX + Layout.slashThickness, slashBottom))
ctx.addLine(to: slashPoint(slashMinX + slant + Layout.slashThickness, slashTop))
ctx.addLine(to: slashPoint(slashMinX + slant, slashTop))
ctx.closePath()
ctx.setFillColor(Palette.ink.cg(alpha: 0.045))
ctx.fillPath()
ctx.restoreGState()

// 3. Aurora + vignette
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: H))
let glow = CGGradient(
    colorsSpace: RGB.space,
    colors: [
        Palette.logoAccent.cg(alpha: 0.12),
        Palette.logoAccent.cg(alpha: 0.0),
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    glow,
    startCenter: CGPoint(x: 160, y: y(40)),
    startRadius: 0,
    endCenter: CGPoint(x: 160, y: y(40)),
    endRadius: 520,
    options: [.drawsAfterEndLocation]
)
let rightGlow = CGGradient(
    colorsSpace: RGB.space,
    colors: [
        Palette.logoAccent.cg(alpha: 0.05),
        Palette.logoAccent.cg(alpha: 0.0),
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    rightGlow,
    startCenter: CGPoint(x: Layout.appsIconCenter.x, y: y(Layout.appsIconCenter.y)),
    startRadius: 0,
    endCenter: CGPoint(x: Layout.appsIconCenter.x, y: y(Layout.appsIconCenter.y)),
    endRadius: 260,
    options: [.drawsAfterEndLocation]
)
let vignette = CGGradient(
    colorsSpace: RGB.space,
    colors: [
        CGColor(colorSpace: RGB.space, components: [0, 0, 0, 0])!,
        CGColor(colorSpace: RGB.space, components: [0, 0, 0, 0.28])!,
    ] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    vignette,
    startCenter: CGPoint(x: W / 2, y: H / 2),
    startRadius: 160,
    endCenter: CGPoint(x: W / 2, y: H / 2),
    endRadius: 580,
    options: [.drawsAfterEndLocation]
)
ctx.restoreGState()

// 4. Drag arrow — in the gap between the 128pt icons, clear of the
//    Applications symlink badge on the lower-left of that icon.
let iconHalf = Layout.iconSize / 2
let arrowStartX = Layout.appIconCenter.x + iconHalf + 24
let arrowTipX = Layout.appsIconCenter.x - iconHalf - 36
let arrowY = y(Layout.appIconCenter.y)

ctx.saveGState()
ctx.setStrokeColor(Palette.logoAccent.cg(alpha: 0.9))
ctx.setLineWidth(2)
ctx.setLineCap(.round)
ctx.beginPath()
ctx.move(to: CGPoint(x: arrowStartX, y: arrowY))
ctx.addLine(to: CGPoint(x: arrowTipX - 11, y: arrowY))
ctx.strokePath()
ctx.restoreGState()

let arrowTip = CGPoint(x: arrowTipX, y: arrowY)
ctx.setFillColor(Palette.logoAccent.cg(alpha: 0.95))
ctx.beginPath()
ctx.move(to: arrowTip)
ctx.addLine(to: CGPoint(x: arrowTip.x - 13, y: arrowTip.y - 6))
ctx.addLine(to: CGPoint(x: arrowTip.x - 13, y: arrowTip.y + 6))
ctx.closePath()
ctx.fillPath()

// 5. Label shelves — Finder draws the names itself in dark ink on a custom
//    picture (cannot be changed). Tight hug-the-text capsules never line up
//    with Finder's metrics; a 128pt-wide shelf under the icon is the
//    electron-builder "bubble" workaround, sized so a few points of drift
//    still read as centered.
func drawLabelPlate(iconCenter: CGPoint) {
    let plateW: CGFloat = 128
    let plateH: CGFloat = 22
    let iconBottom = iconCenter.y + Layout.iconSize / 2
    let plateTop = iconBottom + 7
    let plateRect = rect(iconCenter.x - plateW / 2 - 2, plateTop, plateW, plateH)
    let path = CGPath(
        roundedRect: plateRect,
        cornerWidth: plateH / 2,
        cornerHeight: plateH / 2,
        transform: nil
    )
    ctx.setFillColor(Palette.ink.cg(alpha: 0.88))
    ctx.addPath(path)
    ctx.fillPath()
}

drawLabelPlate(iconCenter: Layout.appIconCenter)
drawLabelPlate(iconCenter: Layout.appsIconCenter)

// MARK: - Header + footer

if
    let source = CGImageSourceCreateWithURL(wordmarkURL as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
{
    let aspect = CGFloat(image.width) / CGFloat(image.height)
    let wmHeight = Layout.wordmarkHeight
    let wmWidth = wmHeight * aspect
    ctx.draw(image, in: rect(
        Layout.wordmarkLeading,
        Layout.wordmarkTop,
        wmWidth,
        wmHeight
    ))
}

if !versionText.isEmpty {
    let font = systemFont(11)
    let line = makeLine("v\(versionText)", font: font, color: Palette.inkFaint.cg())
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    drawLine(line, x: W - 36 - CGFloat(width), textTop: Layout.wordmarkTop + 4)
}

// Hint pill — kept well below Finder's 12pt icon labels (~icon bottom + 20).
// English-only: a DMG background cannot switch with the system language, and
// the window's other labels (volume name, "Applications") are Latin-only too.
let hintFont = systemFont(12)
let hintLine = makeLine(Layout.hintText, font: hintFont, color: Palette.inkMuted.cg())
var hintAscent: CGFloat = 0
var hintDescent: CGFloat = 0
let hintWidth = CTLineGetTypographicBounds(hintLine, &hintAscent, &hintDescent, nil)
let padX: CGFloat = 16
let padY: CGFloat = 7
let pillW = CGFloat(hintWidth) + padX * 2
let pillH = hintAscent + hintDescent + padY * 2
let pillTop = H - Layout.scrollerReserve - 36 - pillH
let pillRect = rect((W - pillW) / 2, pillTop, pillW, pillH)
let pillPath = CGPath(
    roundedRect: pillRect,
    cornerWidth: pillH / 2,
    cornerHeight: pillH / 2,
    transform: nil
)
ctx.setFillColor(Palette.ink.cg(alpha: 0.06))
ctx.addPath(pillPath)
ctx.fillPath()
drawLine(hintLine, x: (W - CGFloat(hintWidth)) / 2, textTop: pillTop + padY)

// MARK: - Encode PNG (144 DPI so it previews at content-point size)

guard let image = ctx.makeImage() else {
    FileHandle.standardError.write("Failed to render image\n".data(using: .utf8)!)
    exit(1)
}
guard
    let dest = CGImageDestinationCreateWithURL(
        outputURL as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    )
else {
    FileHandle.standardError.write("Failed to create destination: \(outputURL.path)\n".data(using: .utf8)!)
    exit(1)
}
let properties: [CFString: Any] = [
    kCGImagePropertyDPIWidth: 144,
    kCGImagePropertyDPIHeight: 144,
]
CGImageDestinationAddImage(dest, image, properties as CFDictionary)
guard CGImageDestinationFinalize(dest) else {
    FileHandle.standardError.write("Failed to write PNG\n".data(using: .utf8)!)
    exit(1)
}
