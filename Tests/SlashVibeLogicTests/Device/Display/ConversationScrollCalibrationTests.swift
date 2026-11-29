#if DEBUG
import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct ConversationScrollCalibrationTests {
    @Test
    func followsComposerColumnWhenSidebarAndInspectorOccupyWindowEdges() throws {
        let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let composer = CGRect(x: 320, y: 700, width: 640, height: 120)
        let point = try #require(ConversationScrollCalibration.point(window: window, composers: [composer]))
        #expect(point.x > 320 && point.x < 960)
        #expect(point.y > 80 && point.y < composer.minY - 80)
    }

    @Test
    func multipleEditorsOrNoComposerRejectCalibration() {
        let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
        let left = CGRect(x: 50, y: 700, width: 500, height: 100)
        let right = CGRect(x: 750, y: 700, width: 500, height: 100)
        #expect(ConversationScrollCalibration.point(window: window, composers: [left, right]) == nil)
        #expect(ConversationScrollCalibration.point(window: window, composers: []) == nil)
        #expect(ConversationScrollCalibration.point(window: window, composers: [CGRect(x: 30, y: 30, width: 400, height: 30)]) == nil)
    }

    @Test
    func ignoresOffscreenEditorAndRecomputesAfterWindowMove() throws {
        let window = CGRect(x: -1400, y: 100, width: 1200, height: 800)
        let composer = CGRect(x: -1100, y: 740, width: 600, height: 100)
        let offscreen = CGRect(x: 50, y: 740, width: 600, height: 100)
        let point = try #require(ConversationScrollCalibration.point(window: window, composers: [composer, offscreen]))
        let moved = try #require(ConversationScrollCalibration.point(window: window.offsetBy(dx: 1500, dy: 50), composers: [composer.offsetBy(dx: 1500, dy: 50)]))
        #expect(moved.x == point.x + 1500)
        #expect(moved.y == point.y + 50)
    }
}
#endif
