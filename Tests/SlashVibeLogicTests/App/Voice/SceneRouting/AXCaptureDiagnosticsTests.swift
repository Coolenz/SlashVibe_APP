import ApplicationServices
import Testing
@testable import SlashVibeInfrastructure

@MainActor
@Suite
struct AXCaptureDiagnosticsTests {
    @Test
    func recordsOnlyBoundedBucketsWithoutContent() {
        var diagnostics = AXCaptureDiagnostics()
        diagnostics.record(AXCandidateNodeAttributes(
            role: "AXTextArea", subrole: nil, value: "private body text", title: nil,
            description: nil, placeholder: nil, frame: nil
        ))
        diagnostics.recordChildren(status: .attributeUnsupported, count: 0)
        let summary = diagnostics.summary
        #expect(summary.contains("textRoles=AXTextArea:1"))
        #expect(summary.contains("valueChars=17"))
        #expect(summary.contains("children=unsupported:1"))
        #expect(!summary.contains("private body text"))

        for index in 0..<800 {
            diagnostics.record(AXCandidateNodeAttributes(
                role: "custom-private-\(index)", subrole: nil, value: nil, title: nil,
                description: nil, placeholder: nil, frame: nil
            ))
            diagnostics.recordChildren(status: .cannotComplete, count: nil)
        }
        #expect(diagnostics.summary.contains("other:800"))
        #expect(diagnostics.summary.contains("children=error:800"))
        #expect(!diagnostics.summary.contains("custom-private"))
        #expect(diagnostics.summary.count < 200)
    }
}
