import AppKit
import SlashVibeDeviceProtocols
import AVFoundation
import SwiftUI

/// Local, muted instructional playback. It never emits tutorial input events.
struct OnboardingMotionView: NSViewRepresentable {
    let resource: String
    let paused: Bool
    var initialPosterResource: String? = nil
    var crop: CGRect? = nil
    var centersCollectionPlayback = false
    var holdsCurrentFrameWhenPaused = false
    var splitFraming: OnboardingSplitFraming? = nil
    var loops = true
    /// Reduce Motion: complete once. Scene-phase pause must not complete.
    var skipToEnd = false
    /// Hold the last frame (packing screen) without treating pause as finished.
    var pinToEnd = false
    var revealAfter: TimeInterval? = nil
    var playbackEndTime: TimeInterval? = nil
    var onReveal: (() -> Void)? = nil
    var onFinished: (() -> Void)? = nil
    var onReady: (() -> Void)? = nil
    var onPlaybackTime: ((String, TimeInterval) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var onFinished: (() -> Void)?
        var onPlaybackTime: ((String, TimeInterval) -> Void)?
        var onReveal: (() -> Void)?
        var onReady: (() -> Void)?
    }

    func makeNSView(context: Context) -> MotionPlayerView {
        let view = MotionPlayerView()
        view.onPlaybackTime = { context.coordinator.onPlaybackTime?($0, $1) }
        view.onFinished = { context.coordinator.onFinished?() }
        view.onReveal = { context.coordinator.onReveal?() }
        view.onReady = { context.coordinator.onReady?() }
        return view
    }

    func updateNSView(_ view: MotionPlayerView, context: Context) {
        context.coordinator.onFinished = onFinished
        context.coordinator.onReveal = onReveal
        context.coordinator.onPlaybackTime = onPlaybackTime
        context.coordinator.onReady = onReady
        view.onPlaybackTime = { context.coordinator.onPlaybackTime?($0, $1) }
        view.onFinished = { context.coordinator.onFinished?() }
        view.onReveal = { context.coordinator.onReveal?() }
        view.configure(
            resource: resource,
            initialPosterResource: initialPosterResource,
            crop: crop,
            centersCollectionPlayback: centersCollectionPlayback,
            holdsCurrentFrameWhenPaused: holdsCurrentFrameWhenPaused,
            splitFraming: splitFraming,
            paused: paused,
            loops: loops,
            skipToEnd: skipToEnd,
            pinToEnd: pinToEnd,
            revealAfter: revealAfter,
            playbackEndTime: playbackEndTime
        )
    }

    static func dismantleNSView(_ view: MotionPlayerView, coordinator: Coordinator) {
        view.stop()
    }

    final class MotionPlayerView: NSView {
        var onFinished: (() -> Void)?
        var onPlaybackTime: ((String, TimeInterval) -> Void)?
        var onReveal: (() -> Void)?
        var onReady: (() -> Void)?
        private let videoLayer = AVPlayerLayer()
        private let mediaLayer = CALayer()
        private let screenFadeLayer = CAGradientLayer()
        private let posterLayer = CALayer()
        private let switchTintLayer = CAShapeLayer()
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var endObserver: NSObjectProtocol?
        private var timeObserver: Any?
        private var displayObserver: NSKeyValueObservation?
        private var hasRenderedFrame = false
        private var resource: String?
        private var loops: Bool?
        private var endpointPoster: NSImage?
        private var crop: CGRect?
        private var paused = false
        private var centersCollectionPlayback = false
        private var holdsCurrentFrameWhenPaused = false
        private var splitFraming: OnboardingSplitFraming?
        private var playbackSeconds: TimeInterval = 0
        private var didNotifyFinished = false
        private var didReveal = false
        private var didNotifyReady = false
        private var didPinToEnd = false
        private var finishGeneration = 0
        private var revealAfter: TimeInterval?
        private var playbackEndTime: TimeInterval?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.addSublayer(mediaLayer)
            posterLayer.contentsGravity = .resizeAspect
            mediaLayer.addSublayer(posterLayer)
            videoLayer.videoGravity = .resizeAspect
            mediaLayer.addSublayer(videoLayer)
            switchTintLayer.fillColor = NSColor(srgbRed: 114.0 / 255, green: 1, blue: 71.0 / 255, alpha: 0.34).cgColor
            mediaLayer.addSublayer(switchTintLayer)
            screenFadeLayer.startPoint = CGPoint(x: 0.5, y: 0)
            screenFadeLayer.endPoint = CGPoint(x: 0.5, y: 1)
            // These are frame-synchronized surfaces, never independent fades.
            for surface in [mediaLayer, screenFadeLayer, posterLayer, videoLayer, switchTintLayer] {
                surface.actions = ["contents": NSNull(), "hidden": NSNull(),
                                   "opacity": NSNull(), "position": NSNull(), "bounds": NSNull(), "path": NSNull(),
                                   "colors": NSNull(), "locations": NSNull(), "transform": NSNull()]
            }
            videoLayer.opacity = 0
        }

        required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

        func configure(
            resource: String,
            initialPosterResource: String?,
            crop: CGRect?,
            centersCollectionPlayback: Bool,
            holdsCurrentFrameWhenPaused: Bool,
            splitFraming: OnboardingSplitFraming?,
            paused: Bool,
            loops: Bool,
            skipToEnd: Bool,
            pinToEnd: Bool,
            revealAfter: TimeInterval?,
            playbackEndTime: TimeInterval? = nil
        ) {
            self.paused = paused
            self.centersCollectionPlayback = centersCollectionPlayback
            self.holdsCurrentFrameWhenPaused = holdsCurrentFrameWhenPaused
            if self.splitFraming != splitFraming {
                self.splitFraming = splitFraming
                needsLayout = true
            }
            if self.crop != crop {
                self.crop = crop
                layer?.masksToBounds = crop != nil
                needsLayout = true
            }
            self.revealAfter = revealAfter
            if self.resource != resource || self.loops != loops || self.playbackEndTime != playbackEndTime {
                precondition(playbackEndTime == nil || (!loops && playbackEndTime!.isFinite && playbackEndTime! > 0.25))
                stop()
                let name = "OnboardingMotion-" + resource
                guard let url = Bundle.main.url(forResource: name, withExtension: "mp4"),
                      let posterURL = Bundle.main.url(forResource: OnboardingMotionGeometry.posterResource(for: resource), withExtension: "jpg"),
                      let poster = NSImage(contentsOf: posterURL) else {
                    preconditionFailure("Missing onboarding motion resource: \(name)")
                }
                self.resource = resource
                self.loops = loops
                self.playbackEndTime = playbackEndTime
                let generation = finishGeneration
                endpointPoster = poster
                if let initialPosterResource {
                    guard let initialURL = Bundle.main.url(forResource: OnboardingMotionGeometry.posterResource(for: initialPosterResource), withExtension: "jpg"),
                          let initial = NSImage(contentsOf: initialURL) else {
                        preconditionFailure("Missing initial onboarding frame: \(initialPosterResource)")
                    }
                    posterLayer.contents = initial
                } else {
                    posterLayer.contents = poster
                }
                let queue = AVQueuePlayer()
                queue.isMuted = true
                let item = AVPlayerItem(url: url)
                if let playbackEndTime {
                    item.forwardPlaybackEndTime = CMTime(seconds: playbackEndTime, preferredTimescale: 600)
                }
                if loops {
                    looper = AVPlayerLooper(player: queue, templateItem: item)
                } else {
                    queue.actionAtItemEnd = .pause
                    queue.insert(item, after: nil)
                    endObserver = NotificationCenter.default.addObserver(
                        forName: .AVPlayerItemDidPlayToEndTime,
                        object: item,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, self.finishGeneration == generation else { return }
                            let duration = item.duration
                            guard duration.isNumeric, duration.seconds > 0.25 else { return }
                            self.holdEndPoster()
                            self.notifyReveal()
                            self.notifyFinished()
                        }
                    }
                }
                if revealAfter != nil || centersCollectionPlayback || onPlaybackTime != nil || resource == "split" {
                    timeObserver = queue.addPeriodicTimeObserver(
                        forInterval: CMTime(seconds: splitFraming != nil || onPlaybackTime != nil ? 1.0 / 60 : 1.0 / 25, preferredTimescale: 600),
                        queue: .main
                    ) { [weak self] time in
                        MainActor.assumeIsolated {
                            guard let self, self.finishGeneration == generation, time.isNumeric else { return }
                            self.playbackSeconds = time.seconds
                            if self.splitFraming != nil { self.layoutPlaybackFrame() }
                            else if self.centersCollectionPlayback { self.needsLayout = true }
                            else { self.updateSwitchTint(in: self.videoLayer.frame) }
                            self.checkReveal(time)
                            self.onPlaybackTime?(resource, time.seconds)
                        }
                    }
                }
                player = queue
                videoLayer.player = queue
                displayObserver = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                    guard layer.isReadyForDisplay else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.finishGeneration == generation else { return }
                        self.hasRenderedFrame = true
                        self.updatePlayback()
                        self.notifyReady()
                    }
                }
                queue.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            updatePlayback()
            if !loops, pinToEnd || skipToEnd { holdEndPoster() }
            if skipToEnd, !loops {
                notifyReveal()
                notifyFinished()
            }
        }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            layoutPlaybackFrame()
        }

        private func layoutPlaybackFrame() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let seconds = didPinToEnd ? TimeInterval.infinity : playbackSeconds
            // Keep the decoding surface and mask at a fixed size. Resizing the
            // AVPlayerLayer on every tick adds surface resizing to the same
            // commit that presents a decoded frame. Transform the group instead.
            mediaLayer.bounds = CGRect(origin: .zero, size: bounds.size)
            if let splitFraming, bounds.width > 0, bounds.height > 0 {
                let destination = splitFraming.frame(at: seconds, in: bounds)
                mediaLayer.position = CGPoint(x: destination.midX, y: destination.midY)
                mediaLayer.transform = CATransform3DMakeScale(destination.width / bounds.width,
                                                             destination.height / bounds.height, 1)
            } else {
                mediaLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
                mediaLayer.transform = CATransform3DIdentity
            }
            let mediaBounds = mediaLayer.bounds
            var frame: CGRect
            if let crop {
                let source = OnboardingMotionGeometry.sourceSize
                let scale = min(mediaBounds.width / crop.width, mediaBounds.height / crop.height)
                frame = CGRect(x: (mediaBounds.width - crop.width * scale) / 2 - crop.minX * scale,
                               y: (mediaBounds.height - crop.height * scale) / 2 - crop.minY * scale,
                               width: source.width * scale, height: source.height * scale)
            } else {
                frame = mediaBounds
            }
            if centersCollectionPlayback && !didPinToEnd {
                frame.origin.y += OnboardingMotionGeometry.collectionVerticalOffset(at: playbackSeconds)
                    * frame.height / OnboardingMotionGeometry.sourceSize.height
            }
            videoLayer.frame = frame
            posterLayer.frame = frame
            switchTintLayer.frame = mediaBounds
            if splitFraming != nil && seconds < OnboardingPosturesLayout.splitExpansionDuration {
                let strength = 1 - OnboardingPosturesLayout.splitExpansionProgress(at: seconds)
                let product = OnboardingMotionGeometry.collectionBounds
                let height = OnboardingMotionGeometry.sourceSize.height
                screenFadeLayer.frame = mediaBounds
                screenFadeLayer.locations = [0, NSNumber(value: product.minY / height),
                    NSNumber(value: (product.minY + product.height * 0.29) / height),
                    NSNumber(value: (product.minY + product.height * 0.58) / height), 1]
                screenFadeLayer.colors = [1 - 0.88 * strength, 1 - 0.88 * strength, 1 - 0.65 * strength, 1, 1]
                    .map { NSColor.white.withAlphaComponent($0).cgColor }
                mediaLayer.mask = screenFadeLayer
            } else { mediaLayer.mask = nil }
            updateSwitchTint(in: frame)
            CATransaction.commit()
        }

        private func updateSwitchTint(in frame: CGRect) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let resource {
                switchTintLayer.path = OnboardingSwitchMask.path(resource: resource, seconds: playbackSeconds,
                    holdingPoster: didPinToEnd || (paused && !holdsCurrentFrameWhenPaused), in: frame)
            }
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updatePlayback()
        }

        private func updatePlayback() {
            let holdingEnd = didPinToEnd
            videoLayer.isHidden = holdingEnd || (paused && !holdsCurrentFrameWhenPaused)
            videoLayer.opacity = hasRenderedFrame ? 1 : 0
            posterLayer.isHidden = hasRenderedFrame && !videoLayer.isHidden
            if (paused && !holdingEnd) || window == nil { player?.pause() }
            else if !holdingEnd {
                // Only joystick demonstrations accelerate; packing and key presses
                // keep their source timing. Item time still drives all cue geometry.
                let rate: Float
                switch resource {
                case "up", "down", "left", "right", "scroll", "result": rate = 1.5
                default: rate = 1
                }
                if player?.rate != rate { player?.rate = rate }
            }
        }

        private func holdEndPoster() {
            // Intro posters are exact endpoint frames. Holding the poster avoids
            // seeking to an asynchronous/empty end time and keeps the shared
            // collection→split boundary stable, including Reduce Motion.
            didPinToEnd = true
            needsLayout = true
            posterLayer.contents = endpointPoster
            posterLayer.isHidden = false
            player?.pause()
            videoLayer.isHidden = true
            notifyReady()
        }

        private func notifyReady() {
            guard !didNotifyReady else { return }
            didNotifyReady = true
            let generation = finishGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.finishGeneration == generation else { return }
                self.onReady?()
            }
        }

        private func checkReveal(_ time: CMTime) {
            guard let revealAfter, time.seconds >= revealAfter else { return }
            notifyReveal()
        }

        private func notifyReveal() {
            guard !didReveal else { return }
            didReveal = true
            let generation = finishGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.finishGeneration == generation else { return }
                self.onReveal?()
            }
        }

        private func notifyFinished() {
            guard !didNotifyFinished else { return }
            didNotifyFinished = true
            let generation = finishGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.finishGeneration == generation else { return }
                self.onFinished?()
            }
        }

        func stop() {
            finishGeneration += 1
            didNotifyFinished = false
            didReveal = false
            didNotifyReady = false
            didPinToEnd = false
            displayObserver?.invalidate()
            displayObserver = nil
            hasRenderedFrame = false
            videoLayer.opacity = 0
            posterLayer.isHidden = false
            if let timeObserver {
                player?.removeTimeObserver(timeObserver)
                self.timeObserver = nil
            }
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player?.removeAllItems()
            videoLayer.player = nil
            player = nil
            resource = nil
            loops = nil
            playbackSeconds = 0
            needsLayout = true
        }
    }
}
