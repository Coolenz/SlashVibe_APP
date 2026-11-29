import Foundation
import SlashVibeDomain
import Testing

// Contract pinned: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md"Host admission validation".
// Positive and negative cases for marker-level structure validation; entropy validity is not in scope (device-side hardware decoding is verified independently).
@Suite
struct DevicePluginDisplayFrameValidatorTests {
    private let parameters = DevicePluginDisplayParameters.current

    @Test
    func baselineFixturePasses() {
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        let rejection = DevicePluginDisplayFrameValidator.validate(
            jpeg: jpeg,
            expectedWidth: parameters.width,
            expectedHeight: parameters.height,
            maxBytes: parameters.maxFrameBytes)
        #expect(rejection == nil)
    }

    @Test
    func oversizeFrameIsTooLarge() {
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        let rejection = DevicePluginDisplayFrameValidator.validate(
            jpeg: jpeg,
            expectedWidth: parameters.width,
            expectedHeight: parameters.height,
            maxBytes: jpeg.count - 1)
        #expect(rejection == .tooLarge)
    }

    @Test
    func wrongDimensionsAreSizeMismatch() {
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG(width: 100, height: 100)
        let rejection = DevicePluginDisplayFrameValidator.validate(
            jpeg: jpeg,
            expectedWidth: parameters.width,
            expectedHeight: parameters.height,
            maxBytes: parameters.maxFrameBytes)
        #expect(rejection == .sizeMismatch)
    }

    @Test
    func progressiveFrameIsRejected() {
        var jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        // SOF0 (0xC0) replaced with SOF2 (0xC2): progressive.
        let sofIndex = jpeg.firstRange(of: Data([0xFF, 0xC0]))!
        jpeg[sofIndex.startIndex + 1] = 0xC2
        let rejection = DevicePluginDisplayFrameValidator.validate(
            jpeg: jpeg,
            expectedWidth: parameters.width,
            expectedHeight: parameters.height,
            maxBytes: parameters.maxFrameBytes)
        #expect(rejection == .progressive)
    }

    @Test
    func malformedFramesAreRejected() {
        let cases: [(String, Data)] = [
            ("empty", Data()),
            ("missing SOI", DevicePluginDisplayFrameFixture.baselineJPEG().dropFirst(2)),
            ("trailing byte after EOI", DevicePluginDisplayFrameFixture.baselineJPEG() + Data([0x00])),
            ("concatenated frames", DevicePluginDisplayFrameFixture.baselineJPEG() + DevicePluginDisplayFrameFixture.baselineJPEG()),
            ("entropy marker break", insertUnexpectedMarker()),
            ("no SOF0", dropStartOfFrame()),
            ("no SOS", dropStartOfScan()),
        ]
        for (name, jpeg) in cases {
            let rejection = DevicePluginDisplayFrameValidator.validate(
                jpeg: Data(jpeg),
                expectedWidth: parameters.width,
                expectedHeight: parameters.height,
                maxBytes: parameters.maxFrameBytes)
            #expect(rejection == .malformed, "\(name) should be malformed, got \(String(describing: rejection))")
        }
    }

    /// Inserts FF C4 (DHT) before EOI at the end of the entropy stream: in segment mode it must carry a valid u16 length field,
    /// and here it sits right against EOI, so length parsing runs past the end and is therefore broken.
    private func insertUnexpectedMarker() -> Data {
        var jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        jpeg.insert(contentsOf: [0xFF, 0xC4], at: jpeg.index(before: jpeg.endIndex))
        return jpeg
    }

    private func dropStartOfFrame() -> Data {
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        let range = jpeg.firstRange(of: Data([0xFF, 0xC0, 0x00, 0x11]))!
        return jpeg[..<range.lowerBound] + jpeg[range.upperBound...]
    }

    private func dropStartOfScan() -> Data {
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        let range = jpeg.firstRange(of: Data([0xFF, 0xDA]))!
        return jpeg[..<range.lowerBound] + jpeg[range.upperBound...]
    }
}
