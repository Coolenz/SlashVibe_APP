import AVFoundation
import Foundation
import Testing
@testable import SlashVibeApp

@Suite
@MainActor
struct OnboardingMotionAssetTests {
    private static let names = ["collection", "split", "button1", "button2", "button3", "up", "down", "left", "right", "scroll", "request", "result"]

    struct GuidanceFrame: Decodable {
        let motion: String
        let amount: Double
        let points: [[Double]]
    }

    private func resource(_ name: String, _ ext: String) throws -> URL {
        let resourceName = ext == "jpg" ? OnboardingMotionGeometry.posterResource(for: name) : "OnboardingMotion-\(name)"
        return try #require(Bundle.main.url(forResource: resourceName, withExtension: ext))
    }

    @Test func everyMovieHasMatchingFrameMetadata() async throws {
        let masks = try JSONDecoder().decode([String: [[[Double]]]].self,
            from: Data(contentsOf: resource("switch-mask", "json")))
        let guidance = try JSONDecoder().decode([String: [GuidanceFrame]].self,
            from: Data(contentsOf: resource("guidance-frames", "json")))
        for name in Self.names {
            let asset = AVURLAsset(url: try resource(name, "mp4"))
            let duration = try await asset.load(.duration)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            let size = try await track.load(.naturalSize)
            let fps = try await track.load(.nominalFrameRate)
            #expect(size == CGSize(width: 2560, height: 1600))
            #expect(abs(fps - 25) < 0.001)
            let count = Int((duration.seconds * 25).rounded())
            let clipMasks = try #require(masks[name])
            #expect(clipMasks.count == count)
            #expect(clipMasks.allSatisfy { $0.isEmpty || ($0.count >= 3 && $0.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isFinite) }) })
            if name != "collection" && name != "split" {
                let frames = try #require(guidance[name])
                #expect(frames.count == count)
                #expect(frames.first?.amount == 0)
                #expect(frames.last?.amount == 0)
                #expect(frames.allSatisfy { (0...1).contains($0.amount) && $0.points.count >= 3 })
            }
        }
    }

    @Test func controllerPostersDoNotReuseTheSplitEndpoint() throws {
        let endpoint = try Data(contentsOf: resource("split", "jpg"))
        let rest = try resource("button1", "jpg")
        for name in Self.names where name != "collection" && name != "split" {
            #expect(try resource(name, "jpg") == rest)
            #expect(try Data(contentsOf: resource(name, "jpg")) != endpoint)
            #expect(Bundle.main.url(forResource: "OnboardingMotion-\(name)", withExtension: "jpg") == nil)
        }
    }

}
