//
//  Pixels: a Swift template for a SlashVibe plugin that draws its own frames.
//
//  It asks for the device screen, draws a moving pattern with CoreGraphics and
//  sends it as JPEG frames. The plugin itself is `PixelsPlugin`; what comes
//  before it is the drawing.
//
//  Build with ./build.sh, then import this directory in the SlashVibe app.
//

import CoreGraphics
import Foundation
import ImageIO

// MARK: - Scene

enum Hue: String {
    case green, blue, orange

    var color: CGColor {
        switch self {
        case .green: CGColor(red: 0.45, green: 1, blue: 0.28, alpha: 1)
        case .blue: CGColor(red: 0.30, green: 0.69, blue: 1, alpha: 1)
        case .orange: CGColor(red: 1, green: 0.60, blue: 0.20, alpha: 1)
        }
    }
}

/// What is on the screen, in logical coordinates: an 800×480 picture whose origin is its top-left corner.
struct Scene {
    var size = CGSize(width: 800, height: 480)
    var hue: Hue = .green
    var speed = 1.0
    var paused = false
    var phase = 0.0
    var ball = CGPoint(x: 400, y: 240)
    var velocity = CGVector(dx: 180, dy: 130)
    let ballRadius: CGFloat = 24

    mutating func advance(by seconds: TimeInterval) {
        guard !paused else { return }
        ball.x += velocity.dx * speed * seconds
        ball.y += velocity.dy * speed * seconds
        if ball.x < ballRadius || ball.x > size.width - ballRadius {
            velocity.dx = -velocity.dx
            ball.x = min(max(ball.x, ballRadius), size.width - ballRadius)
        }
        if ball.y < ballRadius || ball.y > size.height - ballRadius {
            velocity.dy = -velocity.dy
            ball.y = min(max(ball.y, ballRadius), size.height - ballRadius)
        }
        phase += seconds * speed
    }
}

// MARK: - Drawing

func draw(_ scene: Scene, in context: CGContext) {
    context.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1))
    context.fill(CGRect(origin: .zero, size: scene.size))

    // Diagonal stripes that slide to the right.
    context.setStrokeColor(scene.hue.color)
    context.setLineWidth(6)
    let period: CGFloat = 48
    let slide = CGFloat(scene.phase.truncatingRemainder(dividingBy: 1)) * period
    var x = -scene.size.height - period + slide
    while x < scene.size.width + period {
        context.move(to: CGPoint(x: x, y: 0))
        context.addLine(to: CGPoint(x: x - scene.size.height, y: scene.size.height))
        x += period
    }
    context.strokePath()

    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fillEllipse(in: CGRect(x: scene.ball.x - scene.ballRadius, y: scene.ball.y - scene.ballRadius,
                                   width: scene.ballRadius * 2, height: scene.ballRadius * 2))
}

/// One frame as a baseline JPEG in the size the session announced.
func renderFrame(_ scene: Scene, parameters: SlashVibeDisplayParameters) -> Data? {
    guard let bitmap = CGContext(
        data: nil, width: parameters.width, height: parameters.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    // The frame is the logical picture rotated 90° counter-clockwise; the host draws component trees
    // the same way. Picture pixel (x, y), counted from the top-left, lands at frame point (y, x) in
    // CoreGraphics coordinates, whose origin is the bottom-left corner.
    bitmap.translateBy(x: CGFloat(parameters.width), y: 0)
    bitmap.rotate(by: .pi / 2)
    bitmap.translateBy(x: 0, y: CGFloat(parameters.logicalHeight))
    bitmap.scaleBy(x: 1, y: -1)
    var scaled = scene
    scaled.size = CGSize(width: parameters.logicalWidth, height: parameters.logicalHeight)
    draw(scaled, in: bitmap)
    guard let image = bitmap.makeImage() else { return nil }

    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}

// MARK: - Plugin

final class PixelsPlugin: SlashVibeExtension {
    private var scene = Scene()
    private var timer: Timer?
    private var lastTick = ProcessInfo.processInfo.systemUptime

    func activate(_ context: SlashVibeContext) {
        scene.hue = SlashVibe.Config.get("pixels.color")?.stringValue.flatMap(Hue.init(rawValue:)) ?? .green
        scene.speed = Self.boundedSpeed(SlashVibe.Config.get("pixels.speed")?.doubleValue ?? 1)

        SlashVibe.Device.onKey { [weak self] key in self?.keyTapped(key) }
        // Frames are sent only between onVisible and onHidden: outside a session the app closes the connection.
        SlashVibe.Device.onVisible { [weak self] in self?.startTicking() }
        SlashVibe.Device.onHidden { [weak self] in self?.stopTicking() }
        SlashVibe.Config.onChange { [weak self] change in self?.configChanged(change) }

        // The library keeps asking while the screen is busy or no device is connected.
        SlashVibe.Device.start(fps: 30)
    }

    func deactivate() {
        stopTicking()
    }

    private static func boundedSpeed(_ value: Double) -> Double {
        min(max(value.isFinite ? value : 1, 0.25), 8)
    }

    private func keyTapped(_ key: SlashVibeKey) {
        switch key {
        case .key1: scene.paused.toggle()
        case .key2: scene.speed = Self.boundedSpeed(scene.speed * 1.5)
        case .key3: scene.speed = Self.boundedSpeed(scene.speed / 1.5)
        default: break
        }
        SlashVibe.log("\(key.rawValue): \(scene.paused ? "paused" : "running") at speed \(scene.speed)")
    }

    private func configChanged(_ change: SlashVibeConfigChange) {
        switch change.key {
        case "pixels.color": scene.hue = change.value?.stringValue.flatMap(Hue.init(rawValue:)) ?? .green
        case "pixels.speed": scene.speed = Self.boundedSpeed(change.value?.doubleValue ?? 1)
        default: break
        }
    }

    private func startTicking() {
        stopTicking()
        guard let parameters = SlashVibe.Device.parameters else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        // Timer(timeInterval:repeats:block:) + RunLoop add (the main thread is the run loop the library runs)
        let timer = Timer(timeInterval: 1 / Double(parameters.fps), repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    private func stopTicking() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard let parameters = SlashVibe.Device.parameters else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A long stall must not send the ball flying across the canvas.
        scene.advance(by: min(now - lastTick, 0.1))
        lastTick = now
        if let frame = renderFrame(scene, parameters: parameters) {
            SlashVibe.Device.sendFrame(jpeg: frame)
        }
    }
}

SlashVibe.run(PixelsPlugin())
