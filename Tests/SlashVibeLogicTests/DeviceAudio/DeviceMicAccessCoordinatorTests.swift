import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

// Occupancy-semantics pins for the microphone subscription service (ADR 0008 decision 4; plugin-link-v1 "Audio channel · Subscription and lifecycle"):
// multiple subscribers coexist, with no admission rejection; each plugin subscribes to one stream at a time; the termination fact is emitted only on source invalidation,
// and an active unsubscribe produces no event. The assertion of "no event" on the stream uses the fence technique: afterwards produce a known termination, and the first one received must be
// the fence event, proving no event was queued before it.
@Suite
struct DeviceMicAccessCoordinatorTests {
    private let alpha = "a.alpha"
    private let beta = "b.beta"
    private let gamma = "c.gamma"

    @Test
    func subscribeAddsListenersInOrderAndIsIdempotent() async {
        let coordinator = DeviceMicAccessCoordinator()
        await coordinator.subscribe(alpha, origin: .deviceMic)
        await coordinator.subscribe(beta, origin: .deviceMic)
        await coordinator.subscribe(alpha, origin: .deviceMic)

        #expect(await latestListeners(coordinator) == [
            DeviceMicListener(pluginID: alpha, origin: .deviceMic),
            DeviceMicListener(pluginID: beta, origin: .deviceMic),
        ])
    }

    @Test
    func subscribingWithAnotherOriginSwitchesInPlace() async {
        let coordinator = DeviceMicAccessCoordinator()
        await coordinator.subscribe(alpha, origin: .deviceMic)
        await coordinator.subscribe(beta, origin: .deviceMic)

        // Repeated subscription with a different source is a switch: the list position is unchanged, and each plugin still has just one entry.
        await coordinator.subscribe(alpha, origin: .systemMic)

        #expect(await latestListeners(coordinator) == [
            DeviceMicListener(pluginID: alpha, origin: .systemMic),
            DeviceMicListener(pluginID: beta, origin: .deviceMic),
        ])
    }

    /// The snapshot stream is a latest-wins channel with bufferingNewest(1): intermediate states can be bumped out,
    /// so assertions land on the latest snapshot and do not assume each change is delivered as one.
    @Test
    func snapshotStreamDeliversLatestSnapshot() async {
        let coordinator = DeviceMicAccessCoordinator()
        var snapshots = await coordinator.makeSnapshotStream().makeAsyncIterator()
        let initial = await snapshots.next()
        #expect(initial?.listeners.isEmpty == true)

        await coordinator.subscribe(alpha, origin: .systemMic)
        await coordinator.subscribe(beta, origin: .systemMic)
        await coordinator.unsubscribe(alpha)

        let latest = await snapshots.next()
        #expect(latest?.listeners == [DeviceMicListener(pluginID: beta, origin: .systemMic)])
    }

    @Test
    func unsubscribingUnknownListenerIsNoOp() async {
        let coordinator = DeviceMicAccessCoordinator()
        await coordinator.subscribe(alpha, origin: .deviceMic)
        var snapshots = await coordinator.makeSnapshotStream().makeAsyncIterator()
        _ = await snapshots.next()

        // Unsubscribing an id that is not subscribed is a no-op: the list is unchanged and no snapshot is published.
        await coordinator.unsubscribe(beta)
        #expect(await latestListeners(coordinator) == [
            DeviceMicListener(pluginID: alpha, origin: .deviceMic),
        ])

        await coordinator.subscribe(beta, origin: .deviceMic)
        let next = await snapshots.next()
        #expect(next?.listeners == [
            DeviceMicListener(pluginID: alpha, origin: .deviceMic),
            DeviceMicListener(pluginID: beta, origin: .deviceMic),
        ])
    }

    @Test
    func voluntaryUnsubscribeEmitsNoTermination() async {
        let coordinator = DeviceMicAccessCoordinator()
        await coordinator.subscribe(alpha, origin: .deviceMic)
        await coordinator.subscribe(beta, origin: .deviceMic)
        var terminations = await coordinator.makeTerminationStream().makeAsyncIterator()

        await coordinator.unsubscribe(alpha)
        await coordinator.unsubscribe(beta)
        #expect(await latestListeners(coordinator).isEmpty == true)

        // Fence: the termination produced afterwards is the first one on the stream, proving that neither unsubscribe queued an event.
        await coordinator.subscribe(alpha, origin: .deviceMic)
        await coordinator.endAll(origin: .deviceMic, reason: .deviceUnavailable)
        #expect(await terminations.next()
            == DeviceMicTermination(pluginID: alpha, reason: .deviceUnavailable))
    }

    /// Termination falls only on that one source: when the device is unavailable, the `systemMic` subscription does not depend on the device being in the loop and is kept.
    @Test
    func endingAnOriginClearsOnlyItsListenersAndEmitsPerListenerTerminations() async {
        let coordinator = DeviceMicAccessCoordinator()
        await coordinator.subscribe(alpha, origin: .deviceMic)
        await coordinator.subscribe(beta, origin: .deviceMic)
        await coordinator.subscribe(gamma, origin: .systemMic)
        var terminations = await coordinator.makeTerminationStream().makeAsyncIterator()

        await coordinator.endAll(origin: .deviceMic, reason: .deviceUnavailable)

        #expect(await terminations.next()
            == DeviceMicTermination(pluginID: alpha, reason: .deviceUnavailable))
        #expect(await terminations.next()
            == DeviceMicTermination(pluginID: beta, reason: .deviceUnavailable))
        #expect(await latestListeners(coordinator) == [
            DeviceMicListener(pluginID: gamma, origin: .systemMic),
        ])
    }

    @Test
    func endingAnOriginWithoutListenersEmitsNothing() async {
        let coordinator = DeviceMicAccessCoordinator()
        var terminations = await coordinator.makeTerminationStream().makeAsyncIterator()

        await coordinator.endAll(origin: .deviceMic, reason: .interrupted)

        // Fence: the termination produced afterwards is the first one on the stream.
        await coordinator.subscribe(beta, origin: .deviceMic)
        await coordinator.endAll(origin: .deviceMic, reason: .deviceUnavailable)
        #expect(await terminations.next()
            == DeviceMicTermination(pluginID: beta, reason: .deviceUnavailable))
    }

    /// The first value of a newly created snapshot stream is the current state.
    private func latestListeners(
        _ coordinator: DeviceMicAccessCoordinator
    ) async -> [DeviceMicListener] {
        var snapshots = await coordinator.makeSnapshotStream().makeAsyncIterator()
        return await snapshots.next()?.listeners ?? []
    }
}
