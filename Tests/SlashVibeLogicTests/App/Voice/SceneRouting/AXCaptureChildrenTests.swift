import ApplicationServices
import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite
struct AXCaptureChildrenTests {
    @Test(arguments: [AXError.cannotComplete, .invalidUIElement, .apiDisabled])
    func readErrorsRemainFailures(status: AXError) {
        #expect(AXCaptureActor.decodeChildren(status: status, value: nil) == nil)
    }

}
