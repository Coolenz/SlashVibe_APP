import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Which agents the shared hook scenarios run for (design/data-plane.md "Where an agent is registered").
@Suite struct ConformanceRegistrationTests {

    @Test
    func anAgentWithHooksIsNeverLeftOutOfTheScenariosWithoutAReason() {
        for product in AgentProduct.allCases where ConformanceHarness.binding(product) != nil {
            let runs = ConformanceHarness.hookScenarioAgents.contains(product)
            let exempted = ConformanceHarness.hookScenarioExemptions[product] != nil
            #expect(runs || exempted, "\(product) neither runs the shared scenarios nor states why not")
        }
    }

    @Test
    func noSamplesExemptionEndsWhenSamplesArrive() throws {
        // An exemption that says there are no samples must not outlive them; an agent that runs the scenarios needs its samples.
        for product in ConformanceHarness.hookScenarioAgents {
            let binding = try #require(ConformanceHarness.binding(product))
            #expect(FileManager.default.fileExists(atPath: binding.fixturesDirectory.path),
                    "\(product) runs the shared scenarios and has no samples")
        }
        for (product, reason) in ConformanceHarness.hookScenarioExemptions where reason == .noSamples {
            let binding = try #require(ConformanceHarness.binding(product))
            #expect(FileManager.default.fileExists(atPath: binding.fixturesDirectory.path) == false,
                    "\(product) has samples; remove its exemption")
        }
    }
}
