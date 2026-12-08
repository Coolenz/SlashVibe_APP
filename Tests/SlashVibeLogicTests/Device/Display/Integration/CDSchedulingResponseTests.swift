import Foundation
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

/// Timed response while waiting for a device reply: the reply is judged against timeout by the moment I/O recorded, a terminal state that arrived first is not overwritten by a later one,
/// and a reply arriving after the timeout is left for the next wait. Every wait here is judged against real time, so
/// the suite sits in the integration layer (docs/architecture/testing.md "Placing a test").
@Suite(.serialized)
struct CDSchedulingResponseTests {
    enum Reply: Sendable, Equatable {
        case accepted
        case rejected
    }

    @Test
    func receiptIsAvailableWhenConsumerStartsAfterItsOwnTimeoutBudget() async throws {
        let response = CDCTimedResponse<Reply>()
        let received = DispatchTime.now().uptimeNanoseconds
        response.record(.accepted, receivedAt: received)
        try await Task.sleep(for: .milliseconds(30))

        #expect(await response.wait(timeout: .milliseconds(1)) == .accepted)
    }

    @Test
    func firstTerminalReceiptCannotBeOverwrittenByLateRejection() async {
        let response = CDCTimedResponse<Reply>()
        let received = DispatchTime.now().uptimeNanoseconds
        response.record(.accepted, receivedAt: received)
        response.record(.rejected, receivedAt: received + 1)

        #expect(await response.wait(timeout: .milliseconds(1)) == .accepted)
    }

    @Test
    func receiptArrivingAfterATimedOutWaitIsDeliveredToTheNextWait() async {
        let response = CDCTimedResponse<Reply>()
        #expect(await response.wait(timeout: .milliseconds(1)) == nil)

        response.record(.accepted, receivedAt: DispatchTime.now().uptimeNanoseconds)

        #expect(await response.wait(timeout: .milliseconds(1)) == .accepted)
    }

    @Test
    func receiptRecordedFromAnotherQueueCompletesTheWait() async {
        let response = CDCTimedResponse<Reply>()
        DispatchQueue(label: "test.cdc.receipt").async {
            response.record(.accepted, receivedAt: DispatchTime.now().uptimeNanoseconds)
        }

        #expect(await response.wait(timeout: .seconds(1)) == .accepted)
    }
}
