import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing

@Suite(.timeLimit(.minutes(1))) struct TokenWidgetConsentSelectionTests {
    @Test func consentChangesRejectResultsFromBeforeTheChange() async {
        // Disabled: probes already in flight and their late observations do not restore the observation set.
        let pending = PendingProbe()
        let runtime = TokenWidgetRuntimeCoordinator { _, _ in await pending.read() }
        await runtime.update([.codex, .claude])
        let refresh = Task { await runtime.refresh() }
        await pending.waitUntilStarted()
        await runtime.applyConsent([])
        #expect(await runtime.snapshot() == [])
        await pending.finish([.codex, .claude])
        await refresh.value
        await runtime.update([.codex, .claude])
        #expect(await runtime.snapshot() == [])

        // Re-enabled: wait for a new probe round; the result from before disabling is not adopted.
        let probing = PendingProbe()
        let resumed = TokenWidgetRuntimeCoordinator { _, _ in await probing.read() }
        await resumed.update([.codex, .claude])
        let oldRefresh = Task { await resumed.refresh() }
        await probing.waitUntilStarted()
        await resumed.applyConsent([.codex])
        #expect(await resumed.snapshot() == [.codex])
        await resumed.applyConsent([.codex, .claude])
        #expect(await resumed.snapshot() == [.codex])
        await probing.finish([.codex, .claude])
        await oldRefresh.value
        #expect(await resumed.snapshot() == [.codex])
        await probing.setImmediateResult([.claude])
        await resumed.refresh(forceRefresh: true)
        #expect(await resumed.snapshot() == [.claude])

        // A cancelled probe result does not overwrite the current observation.
        let cancelledProbe = PendingProbe()
        await cancelledProbe.setDefaultResult([.claude])
        let cancelled = TokenWidgetRuntimeCoordinator { _, _ in await cancelledProbe.read() }
        await cancelled.update([.claude])
        let cancelledRefresh = Task { await cancelled.refresh() }
        await cancelledProbe.waitUntilStarted()
        cancelledRefresh.cancel()
        await cancelledProbe.finish([])
        await cancelledRefresh.value
        #expect(await cancelled.snapshot() == [.claude])
    }
}

actor PendingProbe {
    private var pending: CheckedContinuation<Set<TokenWidgetProvider>, Never>?
    private var started = false
    private var startedWaiter: CheckedContinuation<Void, Never>?
    private var immediateResult: Set<TokenWidgetProvider>?
    private var defaultResult: Set<TokenWidgetProvider>?
    private var readCount = 0

    func read() async -> Set<TokenWidgetProvider> {
        if let immediateResult { return immediateResult }
        readCount += 1
        // Only the first read can suspend; later reads return the result immediately, so the cancel scenario does not suspend twice.
        guard readCount == 1 else { return defaultResult ?? [] }
        started = true
        startedWaiter?.resume()
        startedWaiter = nil
        return await withCheckedContinuation { pending = $0 }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startedWaiter = $0 }
    }

    func finish(_ result: Set<TokenWidgetProvider>) {
        pending?.resume(returning: result)
        pending = nil
    }

    func setImmediateResult(_ result: Set<TokenWidgetProvider>) { immediateResult = result }

    func setDefaultResult(_ result: Set<TokenWidgetProvider>) { defaultResult = result }
}
