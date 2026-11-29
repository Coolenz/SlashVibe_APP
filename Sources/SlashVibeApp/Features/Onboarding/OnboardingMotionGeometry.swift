import Foundation

/// Generated with the packaged frames. Coordinates are logical 1280×800 points;
/// rendered movies/posters are 2x pixels. UI placement never guesses black margins.
enum OnboardingMotionGeometry {
    /// These clips end on the same button-operation rest frame, not the split endpoint.
    static func posterResource(for motion: String) -> String {
        switch motion {
        case "button1", "button2", "button3", "up", "down", "left", "right", "scroll", "request", "result":
            return "OnboardingMotion-controller-rest"
        default:
            return "OnboardingMotion-" + motion
        }
    }

    private struct CollectionFrame: Decodable {
        let timeSeconds: Double
        let compensationToEndCenter: [Double]
    }
    private struct Manifest: Decodable {
        let sourceSize: [Double]
        let collectionBounds: [Double]
        let agentTransferBounds: [Double]
        let controllerBounds: [Double]
        let collectionFrames: [CollectionFrame]
    }

    private static let manifest: Manifest = {
        guard let url = Bundle.main.url(forResource: "OnboardingMotion-layout", withExtension: "json") else {
            preconditionFailure("Missing rendered onboarding geometry")
        }
        do {
            let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
            precondition(manifest.sourceSize.count == 2 && manifest.sourceSize.allSatisfy { $0 > 0 && $0.isFinite })
            for bounds in [manifest.collectionBounds, manifest.agentTransferBounds, manifest.controllerBounds] {
                precondition(bounds.count == 4 && bounds.allSatisfy(\.isFinite) && bounds[2] > 0 && bounds[3] > 0)
            }
            precondition(manifest.collectionFrames.count > 1)
            for (index, frame) in manifest.collectionFrames.enumerated() {
                precondition(frame.timeSeconds.isFinite && frame.timeSeconds >= 0)
                precondition(frame.compensationToEndCenter.count == 2 && frame.compensationToEndCenter.allSatisfy(\.isFinite))
                if index > 0 { precondition(frame.timeSeconds > manifest.collectionFrames[index - 1].timeSeconds) }
            }
            precondition(abs(manifest.collectionFrames.last!.compensationToEndCenter[1]) < 0.01)
            return manifest
        } catch {
            preconditionFailure("Invalid rendered onboarding geometry: \(error)")
        }
    }()

    /// Keep floor semantics between frames, correcting floating-point error at
    /// exact 25 fps boundaries (for example 1.16 * 25 is slightly below 29).
    static func frameIndex(at seconds: TimeInterval, count: Int) -> Int {
        precondition(seconds.isFinite && count > 0)
        let position = min(max(seconds * 25, 0), Double(count - 1))
        return min(Int(floor(position + 1e-9)), count - 1)
    }

    static var sourceSize: CGSize { CGSize(width: manifest.sourceSize[0], height: manifest.sourceSize[1]) }
    static var collectionBounds: CGRect { rect(manifest.collectionBounds) }
    static var agentTransferBounds: CGRect { rect(manifest.agentTransferBounds) }
    // HTML_Demo/template.html .screen projects its 800×480 board onto the device.
    static let agentTransferScreenBounds = CGRect(x: 527.5, y: 392, width: 250.5, height: 142)
    // HTML_Demo/ae-motion-samples.json: frame 114 is the first after all windows close.
    static let agentCollapseDuration: TimeInterval = 114.0 / 30
    static var controllerBounds: CGRect { rect(manifest.controllerBounds) }
    static var collectionDuration: TimeInterval { manifest.collectionFrames.last!.timeSeconds }
    /// Continuous translation only: preserve device scale and the common endpoint.
    static func collectionVerticalOffset(at seconds: TimeInterval) -> CGFloat {
        precondition(seconds.isFinite)
        let frames = manifest.collectionFrames
        guard seconds > frames[0].timeSeconds else { return frames[0].compensationToEndCenter[1] }
        guard seconds < frames.last!.timeSeconds else { return 0 }
        let upper = frames.firstIndex { $0.timeSeconds >= seconds }!
        let a = frames[upper - 1], b = frames[upper]
        let fraction = (seconds - a.timeSeconds) / (b.timeSeconds - a.timeSeconds)
        return a.compensationToEndCenter[1] + fraction * (b.compensationToEndCenter[1] - a.compensationToEndCenter[1])
    }

    private static func rect(_ values: [Double]) -> CGRect {
        CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }
}
