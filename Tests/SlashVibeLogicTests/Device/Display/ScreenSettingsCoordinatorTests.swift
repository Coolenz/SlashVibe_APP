import SlashVibeDeviceProtocols
import Foundation
import os
import Testing
@testable import SlashVibeApplication
@testable import SlashVibeDomain
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct ScreenSettingsCoordinatorTests {
    @Test(.bug(id: "screen-settings-save-lost-during-volume-write"))
    func savingOtherSettingsDuringVolumeWriteDeliversTheDraftWithoutWaitingForPersistence() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        var draft = settingsValues
        draft.soundEffectsEnabled = false
        await coordinator.updateDraft(draft)
        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        let volumeWrite = try await transport.waitForCommand(count: 2)
        await coordinator.save()
        transport.emitResponse(speakerVolumeResponse(to: volumeWrite, revision: 2, basisPoints: 6000, persistence: .pending))

        let savedSettings = try await transport.waitForCommand(count: 3)
        #expect(savedSettings.expectedRevision == 2)
        #expect(savedSettings.fieldMask == [.soundEffects])
        #expect(savedSettings.values.soundEffectsEnabled == false)
        #expect(savedSettings.speakerVolumeBasisPoints == nil)
    }

    @Test(.bug(id: "pending-screen-volume-prevents-brightness-sync"))
    func queuedBrightnessStillWritesAfterVolumeWriteFails() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        let volumeWrite = try await transport.waitForCommand(count: 2)
        #expect(await coordinator.setBrightness(70))
        transport.emitResponse(errorResponse(kind: .patchResult, status: .busy, requestID: volumeWrite.requestID, revision: 1))

        let brightnessWrite = try await transport.waitForCommand(count: 3)
        #expect(brightnessWrite.fieldMask == [.brightness])
        #expect(brightnessWrite.values.brightnessPercent == 70)
    }

    @Test(.bug(id: "screen-volume-next-target-stalls-after-timeout"))
    func timedOutVolumeWriteLetsTheLatestTargetThroughWithoutReadback() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport, responseTimeout: .milliseconds(350))
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        await coordinator.setSpeakerVolume(6500, bindingGeneration: generation)
        await coordinator.setSpeakerVolume(7000, bindingGeneration: generation)
        let latest = try await transport.waitForCommand(count: 3)

        #expect(transport.commands.map(\.kind) == [.getSnapshot, .applyPatch, .applyPatch])
        #expect(transport.commands.compactMap(\.speakerVolumeBasisPoints) == [6000, 7000])
        #expect(latest.expectedRevision == 1)
        #expect(await coordinator.snapshot().speakerVolume == .ready(7000))
    }

    @Test(.bug(id: "screen-volume-stalls-after-unconfirmed-settings-write"))
    func ordinarySettingsReconciliationFailureDoesNotBlockTheNextVolumeWrite() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        #expect(await coordinator.setSoundEffectsEnabled(false))
        let settingsWrite = try await transport.waitForCommand(count: 2)
        transport.emitResponse(errorResponse(kind: .patchResult, status: .applyFailed,
                                             requestID: settingsWrite.requestID, revision: 1))
        let reconcile = try await transport.waitForCommand(count: 3)
        transport.emitResponse(errorResponse(kind: .snapshot, status: .busy,
                                             requestID: reconcile.requestID, revision: 1))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .outcomeUnknown && $0.pendingRequestID == nil }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        let volumeWrite = try await transport.waitForCommand(count: 4)

        #expect(volumeWrite.kind == .applyPatch)
        #expect(volumeWrite.speakerVolumeBasisPoints == 6000)
        #expect(volumeWrite.fieldMask.isEmpty)
    }

    @Test
    func unsetVolumeReportsScreenGainAndDoesNotWriteAHostValue() async throws {
        let transport = SettingsTransportSpy()
        let route = OSAllocatedUnfairLock<(usbID: UInt64?, owner: ScreenSettingsCoordinator.SpeakerGainOwner)>(
            initialState: (nil, .unknown))
        let coordinator = ScreenSettingsCoordinator(
            transport: transport,
            speakerRouteChanged: { usbID, owner in route.withLock { $0 = (usbID, owner) } }
        )
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue, physicalUSBRegistryID: 42))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(
            to: initialRead, revision: 1, basisPoints: 10000, state: .unset))

        _ = try await waitForSnapshot(coordinator) {
            $0.pendingRequestID == nil && $0.speakerVolume == .ready(10000)
        }
        #expect(route.withLock { $0.owner } == .screen)
        #expect(route.withLock { $0.usbID } == 42)
        // A device that reports unset is left alone until the user moves the slider; no host volume is written on connection.
        #expect(transport.commands.count == 1)

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        let volumeWrite = try await transport.waitForCommand(count: 2)
        #expect(volumeWrite.kind == .applyPatch)
        #expect(volumeWrite.speakerVolumeBasisPoints == 6000)
        #expect(volumeWrite.expectedBindingGeneration == generation)
        transport.emitResponse(speakerVolumeResponse(
            to: volumeWrite, revision: 2, basisPoints: 6000, persistence: .pending))

        _ = try await waitForSnapshot(coordinator) { $0.pendingRequestID == nil && $0.speakerVolume == .ready(6000) }
        #expect(route.withLock { $0.owner } == .screen)
        #expect(transport.commands.count == 2)
    }

    @Test
    func volumeWriteRetriesOnceAfterBusyThenAppliesTheTarget() async throws {
        let applies = OSAllocatedUnfairLock(initialState: 0)
        let transport = SettingsTransportSpy { command, _ in
            guard command.kind == .applyPatch else { return .none }
            let count = applies.withLock { $0 += 1; return $0 }
            return count == 1
                ? .respond(speakerVolumeFailureResponse(
                    to: command, status: .busy, revision: 0, basisPoints: 0))
                : .none
        }
        let coordinator = ScreenSettingsCoordinator(transport: transport, retryBackoff: .milliseconds(10))
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        _ = try await transport.waitForCommand(count: 2)
        let retry = try await transport.waitForCommand(count: 3)
        #expect(retry.speakerVolumeBasisPoints == 6000)
        #expect(retry.expectedRevision == 1)
        transport.emitResponse(speakerVolumeResponse(to: retry, revision: 2, basisPoints: 6000))

        let applied = try await waitForSnapshot(coordinator) {
            $0.pendingRequestID == nil && $0.speakerVolume == .ready(6000) && $0.speakerVolumeFailure == nil
        }
        #expect(applied.failure == nil)
        #expect(applied.speakerVolumeFailure == nil)
        #expect(transport.commands.map(\.kind) == [.getSnapshot, .applyPatch, .applyPatch])
    }

    @Test
    func volumeWriteRetriesOnceThenFallsBackToDeviceValueWithoutCorruptingSettingsFailure() async throws {
        let transport = SettingsTransportSpy { command, _ in
            guard command.kind == .applyPatch else { return .none }
            return .respond(speakerVolumeFailureResponse(
                to: command, status: .busy, revision: 0, basisPoints: 0))
        }
        let coordinator = ScreenSettingsCoordinator(transport: transport, retryBackoff: .milliseconds(10))
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        _ = try await transport.waitForCommand(count: 3)

        let rolledBack = try await waitForSnapshot(coordinator) {
            $0.pendingRequestID == nil && $0.speakerVolume == .ready(5000) && $0.speakerVolumeFailure != nil
        }
        #expect(rolledBack.speakerVolumeFailure == .response(status: .busy, detail: 7))
        #expect(rolledBack.failure == nil)
        #expect(rolledBack.authoritative?.revision == 1)
        #expect(transport.commands.map(\.kind) == [.getSnapshot, .applyPatch, .applyPatch])
    }

    @Test
    func volumeWriteConflictFallsBackToDeviceValueWithoutResend() async throws {
        let transport = SettingsTransportSpy { command, _ in
            guard command.kind == .applyPatch else { return .none }
            return .respond(speakerVolumeFailureResponse(
                to: command, status: .revisionConflict, revision: 2, basisPoints: 5500))
        }
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        let rolledBack = try await waitForSnapshot(coordinator) {
            $0.pendingRequestID == nil && $0.speakerVolume == .ready(5500) && $0.speakerVolumeFailure != nil
        }
        #expect(rolledBack.speakerVolumeFailure == .response(status: .revisionConflict, detail: 7))
        #expect(rolledBack.failure == nil)
        #expect(transport.commands.map(\.kind) == [.getSnapshot, .applyPatch])
    }

    @Test
    func volumeWriteTimeoutRetriesOnceThenFallsBackToDeviceValue() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(
            transport: transport,
            responseTimeout: .milliseconds(50),
            retryBackoff: .milliseconds(2)
        )
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        _ = try await transport.waitForCommand(count: 3)

        let rolledBack = try await waitForSnapshot(coordinator) {
            $0.pendingRequestID == nil && $0.speakerVolume == .ready(5000) && $0.speakerVolumeFailure != nil
        }
        #expect(rolledBack.speakerVolumeFailure == .responseTimeout)
        #expect(rolledBack.failure == nil)
        #expect(transport.commands.map(\.kind) == [.getSnapshot, .applyPatch, .applyPatch])
    }

    @Test
    func volumeWriteSuccessClearsTheTargetSoALaterReadbackWins() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        let generation = EndpointBindingGeneration(rawValue: 9)
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: generation.rawValue))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000))
        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(5000) }

        await coordinator.setSpeakerVolume(6000, bindingGeneration: generation)
        let volumeWrite = try await transport.waitForCommand(count: 2)
        transport.emitResponse(speakerVolumeResponse(to: volumeWrite, revision: 2, basisPoints: 6000))
        _ = try await waitForSnapshot(coordinator) {
            $0.pendingRequestID == nil && $0.authoritative?.revision == 2 && $0.speakerVolume == .ready(6000)
        }

        await coordinator.reload()
        let reload = try await transport.waitForCommand(count: 3)
        transport.emitResponse(speakerVolumeResponse(to: reload, revision: 3, basisPoints: 4500))

        _ = try await waitForSnapshot(coordinator) { $0.speakerVolume == .ready(4500) }
    }

    @Test(.bug(id: "idle-screen-volume-polls-before-brightness-sync"))
    func existingPendingVolumeDoesNotDelayBrightnessRestoreOnConnection() async throws {
        let transport = SettingsTransportSpy()
        let store = BrightnessStoreStub(stored: 70)
        let coordinator = ScreenSettingsCoordinator(transport: transport, brightnessStore: store.makeStore())
        await coordinator.start()
        transport.emitConnection(readyState(bindingGeneration: 9))
        let initialRead = try await transport.waitForCommand(count: 1)
        transport.emitResponse(speakerVolumeResponse(to: initialRead, revision: 1, basisPoints: 5000, persistence: .pending))

        let brightnessWrite = try await transport.waitForCommand(count: 2)
        #expect(brightnessWrite.fieldMask == [.brightness])
        #expect(brightnessWrite.values.brightnessPercent == 70)
    }

    @Test
    func soundEffectsEntryChangesOnlySoundEffectsAndWaitsForDeviceConfirmation() async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        for (index, enabled) in [false, true].enumerated() {
            #expect(await coordinator.setSoundEffectsEnabled(enabled))
            let patch = try await transport.waitForCommand(count: index + 2)
            var expected = settingsValues
            expected.soundEffectsEnabled = enabled
            #expect(patch.kind == .applyPatch)
            #expect(patch.fieldMask == [.soundEffects])
            #expect(patch.values == expected)
            #expect(await coordinator.snapshot().phase == .saving)
            #expect(!(await coordinator.setSoundEffectsEnabled(!enabled)))
            transport.emitResponse(ScreenSettingsResponse(
                kind: .patchResult,
                status: .ok,
                requestID: patch.requestID,
                authoritativeSnapshot: ScreenSettingsSnapshot(
                    revision: UInt32(index + 2), values: expected
                ),
                fieldMask: [.soundEffects],
                detail: 0
            ))
            let loaded = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
            #expect(loaded.authoritative?.values == expected)
        }
    }

    @Test(arguments: [false, true])
    func directEntryDoesNotOverwriteAnUnsavedDraftOrSendWhileDisconnected(isBrightnessEntry: Bool) async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        // With an unsaved draft the desired value is still recorded (it is user configuration), just not sent and the draft is untouched.
        if isBrightnessEntry {
            #expect(await coordinator.setBrightness(50))
        } else {
            #expect(!(await coordinator.setSoundEffectsEnabled(false)))
        }
        #expect(await coordinator.snapshot().draft == draft)
        #expect(transport.commands.count == 1)
        transport.emitConnection(.disconnected)
        _ = try await waitForSnapshot(coordinator) { $0.phase == .reconnecting }
        if isBrightnessEntry {
            #expect(await coordinator.setBrightness(50))
        } else {
            #expect(!(await coordinator.setSoundEffectsEnabled(false)))
        }
        #expect(transport.commands.count == 1)
    }

    /// Brightness downlink and slider follow: an in-flight request is not rejected, only the latest desired value is recorded; after the confirm reply it is resent automatically,
    /// until the device value equals the desired value.
    @Test
    func brightnessEntryFollowsTheSliderAndRepeatsUntilTheDeviceConfirms() async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        #expect(await coordinator.setBrightness(40))
        let first = try await transport.waitForCommand(count: 2)
        #expect(first.kind == .applyPatch)
        #expect(first.fieldMask == [.brightness])
        #expect(first.values.brightnessPercent == 40)
        #expect(await coordinator.snapshot().phase == .saving)

        // Drag follow: a new value during the in-flight period replaces the desired value without sending a new command.
        #expect(await coordinator.setBrightness(80))
        #expect(await coordinator.setBrightness(30))
        #expect(transport.commands.count == 2)

        transport.emitResponse(okPatchResponse(requestID: first.requestID, revision: 2, brightness: 40))

        // The confirm reply triggers a resend: the latest desired value 30 is resent at the new authoritative revision (the resend follows right after .loaded,
        // the intermediate state is unobservable, so the second command is used directly as evidence).
        let second = try await transport.waitForCommand(count: 3)
        #expect(second.values.brightnessPercent == 30)
        #expect(second.expectedRevision == 2)
        transport.emitResponse(okPatchResponse(requestID: second.requestID, revision: 3, brightness: 30))
        let final = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
        #expect(final.authoritative?.values.brightnessPercent == 30)
        #expect(transport.commands.count == 3)
    }

    /// Reconciliation is bounded: after the device rejects a downlink, the stale snapshot read back by reconciliation no longer triggers a resend; the next time the connection is ready
    /// it is read in from configuration again and each is sent once (.bug(id: "screen-brightness-reconcile-loop")).
    @Test
    func rejectedBrightnessIsNotResentUntilTheNextConnection() async throws {
        let store = BrightnessStoreStub(stored: 45)
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport, brightnessStore: store.makeStore())
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 1))
        let patch = try await transport.waitForCommand(count: 2)
        transport.emitResponse(errorResponse(kind: .patchResult, status: .applyFailed, requestID: patch.requestID, revision: 999))

        let reconcile = try await transport.waitForCommand(count: 3)
        #expect(reconcile.kind == .getSnapshot)
        transport.emitResponse(okResponse(requestID: reconcile.requestID, revision: 2))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
        #expect(transport.commands.count == 3)
    }

    /// Delivered at startup: when the device is connected before the app starts, the coordinator reads the ready state at startup and fetches the snapshot,
    /// and the host-configured brightness is reconciled and sent down accordingly, without the user dragging the slider again.
    @Test
    func storedBrightnessIsDeliveredOnTheFirstSnapshotAfterStartup() async throws {
        let store = BrightnessStoreStub(stored: 70)
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport, brightnessStore: store.makeStore())
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)
        #expect(get.kind == .getSnapshot)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 1))

        let patch = try await transport.waitForCommand(count: 2)
        #expect(patch.kind == .applyPatch)
        #expect(patch.fieldMask == [.brightness])
        #expect(patch.values.brightnessPercent == 70)
        #expect(patch.expectedRevision == 1)
    }

    /// The desired value is the user configuration: brightness written from the always-visible row and saved in the Screen settings area both land in host configuration, and the next launch
    /// still goes by it.
    @Test
    func brightnessWritesUpdateTheHostConfiguration() async throws {
        let store = BrightnessStoreStub(stored: nil)
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport, brightnessStore: store.makeStore())
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 1))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        #expect(await coordinator.setBrightness(45))
        #expect(store.values == [45])

        let patch = try await transport.waitForCommand(count: 2)
        transport.emitResponse(okPatchResponse(requestID: patch.requestID, revision: 2, brightness: 45))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        var draft = settingsValues
        draft.brightnessPercent = 85
        await coordinator.updateDraft(draft)
        await coordinator.save()
        #expect(store.values == [45, 85])
    }

    /// Out-of-range values are rejected directly with no command sent and the snapshot untouched: the contract of the direct-write entry is to return whether the request was accepted.
    @Test
    func brightnessEntryRejectsOutOfRangePercent() async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        #expect(!(await coordinator.setBrightness(10)))
        #expect(!(await coordinator.setBrightness(150)))
        #expect(await coordinator.snapshot().phase == .loaded)
        #expect(transport.commands.count == 1)
    }

    /// When the device is temporarily unreachable the desired value is recorded first and delivered automatically after the snapshot is read back on reconnect: the resend semantics of idempotent downlink.
    @Test
    func brightnessEntryRecordsTheValueWhileDisconnectedAndDeliversAfterReconnect() async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        transport.emitConnection(.disconnected)
        _ = try await waitForSnapshot(coordinator) { $0.phase == .reconnecting }
        #expect(await coordinator.setBrightness(70))
        #expect(transport.commands.count == 1)

        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 2)
        #expect(get.kind == .getSnapshot)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 7))

        let patch = try await transport.waitForCommand(count: 3)
        #expect(patch.kind == .applyPatch)
        #expect(patch.fieldMask == [.brightness])
        #expect(patch.values.brightnessPercent == 70)
        #expect(patch.expectedRevision == 7)
    }

    @Test
    func readyFetchesAuthoritativeSnapshot() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(readyState())

        let get = try await transport.waitForCommand(count: 1)
        #expect(get.kind == .getSnapshot)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 4))

        let loaded = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
        #expect(loaded.authoritative?.revision == 4)
        #expect(loaded.draft == loaded.authoritative?.values)
    }
    @Test
    func disconnectedPatchBecomesUnknownAndReconnectOnlyGets() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(readyState())
        let firstGet = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: firstGet.requestID, revision: 1))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()
        let patch = try await transport.waitForCommand(count: 2)
        #expect(patch.kind == .applyPatch)

        transport.emitConnection(.disconnected)
        let unknown = try await waitForSnapshot(coordinator) { $0.phase == .outcomeUnknown }
        #expect(unknown.draft?.brightnessPercent == 80)

        transport.emitConnection(readyState())
        let reconcile = try await transport.waitForCommand(count: 3)
        #expect(reconcile.kind == .getSnapshot)
        #expect(transport.commands.count == 3)
        transport.emitResponse(okResponse(requestID: reconcile.requestID, revision: 2))

        let loaded = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
        #expect(loaded.authoritative?.revision == 2)
        #expect(loaded.draft?.brightnessPercent == settingsValues.brightnessPercent)
    }
    @Test
    func revisionConflictKeepsDraftAndAdoptsScreenAuthority() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 4))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()
        let patch = try await transport.waitForCommand(count: 2)
        #expect(patch.expectedRevision == 4)
        #expect(patch.fieldMask == [.brightness])

        var screenValues = settingsValues
        screenValues.soundEffectsEnabled = false
        transport.emitResponse(ScreenSettingsResponse(
            kind: .patchResult,
            status: .revisionConflict,
            requestID: patch.requestID,
            authoritativeSnapshot: ScreenSettingsSnapshot(revision: 5, values: screenValues),
            fieldMask: .known,
            detail: 0
        ))

        let conflict = try await waitForSnapshot(coordinator) { $0.phase == .error }
        #expect(conflict.authoritative?.revision == 5)
        #expect(conflict.authoritative?.values == screenValues)
        #expect(conflict.draft == draft)
        #expect(conflict.failure == .response(status: .revisionConflict, detail: 0))
    }
    @Test
    func lostPatchResponseRetriesIdenticalCommandAndCompletesOnce() async throws {
        let transport = SettingsTransportSpy { command, attempt in
            guard command.kind == .applyPatch, attempt == 2 else { return .none }
            return .respond(ScreenSettingsResponse(
                kind: .patchResult,
                status: .ok,
                requestID: command.requestID,
                authoritativeSnapshot: ScreenSettingsSnapshot(
                    revision: 2,
                    values: command.values
                ),
                fieldMask: command.fieldMask,
                detail: 0
            ))
        }
        let coordinator = retryingCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 1))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()

        let loaded = try await waitForSnapshot(coordinator) {
            $0.phase == .loaded && $0.authoritative?.revision == 2
        }
        let patches = transport.commands.filter { $0.kind == .applyPatch }
        #expect(patches.count == 2)
        #expect(patches[0] == patches[1])

        let lateResponse = ScreenSettingsResponse(
            kind: .patchResult,
            status: .revisionConflict,
            requestID: patches[0].requestID,
            authoritativeSnapshot: ScreenSettingsSnapshot(revision: 3, values: settingsValues),
            fieldMask: .known,
            detail: 0
        )
        transport.emitResponse(lateResponse)
        var quiet = 0
        // wait-exempt: a quiet period: the snapshot stays as loaded for 20 ms after the late response.
        while quiet < 20, await coordinator.snapshot() == loaded {
            try await Task.sleep(for: .milliseconds(1))
            quiet += 1
        }
        #expect(await coordinator.snapshot() == loaded)
    }

    @Test
    func exhaustedPatchRetriesBecomeUnknownAndImmediatelyReconcile() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = retryingCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: get.requestID, revision: 1))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()

        let reconcile = try await transport.waitForCommand(count: 5)
        #expect(reconcile.kind == .getSnapshot)
        let unknown = await coordinator.snapshot()
        let patches = transport.commands.filter { $0.kind == .applyPatch }
        #expect(patches.count == 3)
        #expect(patches.allSatisfy { $0 == patches[0] })
        #expect(unknown.failure == .responseTimeout)
        #expect(unknown.draft == draft)
        transport.emitResponse(okResponse(requestID: reconcile.requestID, revision: 2))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
    }
    @Test
    func revisionConflictGetPayloadDoesNotBecomeAuthority() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(readyState())
        let get = try await transport.waitForCommand(count: 1)

        transport.emitResponse(errorResponse(
            kind: .snapshot,
            status: .revisionConflict,
            requestID: get.requestID,
            revision: 999
        ))

        let failure = try await waitForSnapshot(coordinator) { $0.phase == .error }
        #expect(failure.authoritative == nil)
        #expect(failure.draft == nil)
        #expect(failure.failure == .response(status: .revisionConflict, detail: 7))
    }

    @Test(arguments: [
        (ScreenSettingsStatus.busy, false, true),
        (.applyFailed, true, true),
        (.persistFailed, true, false),
    ])
    func failedPatchReconcilesWithoutAdoptingTheDiagnosticSnapshot(
        status: ScreenSettingsStatus,
        expectsUnknownPhase: Bool,
        assertsSnapshotIdentity: Bool
    ) async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()
        let patch = try await transport.waitForCommand(count: 2)

        transport.emitResponse(errorResponse(
            kind: .patchResult,
            status: status,
            requestID: patch.requestID,
            revision: 999
        ))

        let reconcile = try await transport.waitForCommand(count: 3)
        #expect(reconcile.kind == .getSnapshot)
        let unknown = await coordinator.snapshot()
        if expectsUnknownPhase {
            #expect(unknown.phase == .outcomeUnknown)
        }
        if assertsSnapshotIdentity {
            #expect(unknown.authoritative == ScreenSettingsSnapshot(revision: 1, values: settingsValues))
            #expect(unknown.draft == draft)
            #expect(unknown.failure == .response(status: status, detail: 7))
        }
        transport.emitResponse(okResponse(requestID: reconcile.requestID, revision: 2))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
    }

    @Test
    func patchWriteFailureImmediatelyReconcilesWhenConnectionRemainsReady() async throws {
        let transport = SettingsTransportSpy { command, _ in
            command.kind == .applyPatch ? .fail : .none
        }
        let coordinator = ScreenSettingsCoordinator(
            transport: transport,
            maximumSendAttempts: 1
        )
        await coordinator.start()
        transport.emitConnection(readyState())
        let initialGet = try await transport.waitForCommand(count: 1)
        transport.emitResponse(okResponse(requestID: initialGet.requestID, revision: 1))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }

        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()

        let reconcile = try await transport.waitForCommand(count: 3)
        #expect(reconcile.kind == .getSnapshot)
        let unknown = await coordinator.snapshot()
        #expect(unknown.phase == .outcomeUnknown)
        #expect(unknown.failure == .transport)
        transport.emitResponse(okResponse(requestID: reconcile.requestID, revision: 2))
        _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
    }

    @Test
    func unsolicitedSnapshotIsIgnored() async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        let before = await coordinator.snapshot()
        let unsolicited = okResponse(requestID: 0, revision: 999)
        transport.emitResponse(unsolicited)
        var quiet = 0
        // wait-exempt: a quiet period: the snapshot does not change for 20 ms after the unsolicited response.
        while quiet < 20, await coordinator.snapshot() == before {
            try await Task.sleep(for: .milliseconds(1))
            quiet += 1
        }
        #expect(await coordinator.snapshot() == before)
    }

    @Test
    func orientationChangeUsesAtomicTransformFieldMask() async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        var draft = settingsValues
        draft.joystickOrientation = .rotateLeft90
        await coordinator.updateDraft(draft)
        await coordinator.save()

        let patch = try await transport.waitForCommand(count: 2)
        #expect(patch.fieldMask == [.joystickOrientation])
    }

    @Test(arguments: [ScreenSettingsStatus.busy, .revisionConflict])
    func reconcileGetErrorCannotClearUncertainPatch(status: ScreenSettingsStatus) async throws {
        let (coordinator, transport) = try await loadedCoordinator()
        var draft = settingsValues
        draft.brightnessPercent = 80
        await coordinator.updateDraft(draft)
        await coordinator.save()
        _ = try await transport.waitForCommand(count: 2)
        transport.emitConnection(.disconnected)
        _ = try await waitForSnapshot(coordinator) { $0.phase == .outcomeUnknown }

        transport.emitConnection(readyState())
        let reconcile = try await transport.waitForCommand(count: 3)
        transport.emitResponse(errorResponse(
            kind: .snapshot,
            status: status,
            requestID: reconcile.requestID,
            revision: 999
        ))

        let unknown = try await waitForSnapshot(coordinator) {
            $0.phase == .outcomeUnknown && $0.failure == .response(status: status, detail: 7)
        }
        #expect(unknown.authoritative == ScreenSettingsSnapshot(revision: 1, values: settingsValues))
        #expect(unknown.draft == draft)
    }

    @Test
    func deviceWithoutCapabilityIsUnsupported() async throws {
        let transport = SettingsTransportSpy()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        await coordinator.start()
        var state = readyState()
        state.deviceInfo?.supportsConfigSyncV2 = false
        transport.emitConnection(state)

        let snapshot = try await waitForSnapshot(coordinator) { $0.phase == .unsupported }
        #expect(snapshot.authoritative == nil)
        #expect(transport.commands.isEmpty)
    }

}

private let settingsValues = ScreenSettingsValues(
    joystickOrientation: .rotateRight90,
    brightnessPercent: 60,
    soundEffectsEnabled: true,
    startupSoundEnabled: true,
    startupPreset: .mac
)

private func okResponse(requestID: UInt32, revision: UInt32) -> ScreenSettingsResponse {
    ScreenSettingsResponse(
        kind: .snapshot,
        status: .ok,
        requestID: requestID,
        authoritativeSnapshot: ScreenSettingsSnapshot(revision: revision, values: settingsValues),
        fieldMask: .known,
        detail: 0
    )
}

private func speakerVolumeResponse(
    to command: ScreenSettingsCommand, revision: UInt32, basisPoints: UInt16,
    state: ScreenSpeakerVolumeReading.State = .set,
    persistence: ScreenSpeakerVolumeReading.Persistence = .stored
) -> ScreenSettingsResponse {
    ScreenSettingsResponse(
        kind: command.kind == .getSnapshot ? .snapshot : .patchResult,
        status: .ok,
        requestID: command.requestID,
        authoritativeSnapshot: ScreenSettingsSnapshot(
            revision: revision, values: settingsValues,
            speakerVolume: .init(basisPoints: basisPoints, state: state, persistence: persistence)),
        fieldMask: [],
        detail: 0)
}

private func speakerVolumeFailureResponse(
    to command: ScreenSettingsCommand,
    status: ScreenSettingsStatus,
    revision: UInt32,
    basisPoints: UInt16,
    detail: UInt32 = 7
) -> ScreenSettingsResponse {
    ScreenSettingsResponse(
        kind: .patchResult,
        status: status,
        requestID: command.requestID,
        authoritativeSnapshot: ScreenSettingsSnapshot(
            revision: revision, values: settingsValues,
            speakerVolume: .init(basisPoints: basisPoints, state: .set, persistence: .stored)),
        fieldMask: [],
        detail: detail
    )
}

private func okPatchResponse(
    requestID: UInt32, revision: UInt32, brightness: UInt8
) -> ScreenSettingsResponse {
    var values = settingsValues
    values.brightnessPercent = brightness
    return ScreenSettingsResponse(
        kind: .patchResult,
        status: .ok,
        requestID: requestID,
        authoritativeSnapshot: ScreenSettingsSnapshot(revision: revision, values: values),
        fieldMask: [.brightness],
        detail: 0
    )
}

private func errorResponse(
    kind: ScreenSettingsResponseKind,
    status: ScreenSettingsStatus,
    requestID: UInt32,
    revision: UInt32
) -> ScreenSettingsResponse {
    var diagnosticValues = settingsValues
    diagnosticValues.brightnessPercent = 100
    return ScreenSettingsResponse(
        kind: kind,
        status: status,
        requestID: requestID,
        authoritativeSnapshot: ScreenSettingsSnapshot(
            revision: revision,
            values: diagnosticValues
        ),
        fieldMask: .known,
        detail: 7
    )
}

private func loadedCoordinator() async throws -> (
    ScreenSettingsCoordinator,
    SettingsTransportSpy
) {
    let transport = SettingsTransportSpy()
    let coordinator = ScreenSettingsCoordinator(transport: transport)
    await coordinator.start()
    transport.emitConnection(readyState())
    let get = try await transport.waitForCommand(count: 1)
    transport.emitResponse(okResponse(requestID: get.requestID, revision: 1))
    _ = try await waitForSnapshot(coordinator) { $0.phase == .loaded }
    return (coordinator, transport)
}

private func readyState(
    bindingGeneration: UInt64? = nil, physicalUSBRegistryID: UInt64? = nil
) -> ScreenConnectionState {
    ScreenConnectionState(
        phase: .ready,
        deviceInfo: ScreenDeviceInfo(
            deviceID: "P4",
            firmwareVersion: "test",
            supportsConfigSyncV2: true
        ),
        bindingGeneration: bindingGeneration.map(EndpointBindingGeneration.init(rawValue:)),
        physicalUSBRegistryID: physicalUSBRegistryID
    )
}

private func retryingCoordinator(
    transport: SettingsTransportSpy
) -> ScreenSettingsCoordinator {
    ScreenSettingsCoordinator(
        transport: transport,
        responseTimeout: .milliseconds(15),
        maximumSendAttempts: 3,
        retryBackoff: .milliseconds(2)
    )
}

private func waitForSnapshot(
    _ coordinator: ScreenSettingsCoordinator,
    sourceLocation: SourceLocation = #_sourceLocation,
    where predicate: @escaping @Sendable (ScreenSettingsSyncSnapshot) -> Bool
) async throws -> ScreenSettingsSyncSnapshot {
    let matched = OSAllocatedUnfairLock<ScreenSettingsSyncSnapshot?>(initialState: nil)
    let held = await eventuallyHolds(
        "the settings snapshot reached the expected state",
        sourceLocation: sourceLocation
    ) {
        let snapshot = await coordinator.snapshot()
        guard predicate(snapshot) else { return false }
        matched.withLock { $0 = snapshot }
        return true
    }
    guard held, let snapshot = matched.withLock({ $0 }) else { throw SettingsTestError.timeout }
    return snapshot
}

private enum SettingsTestError: Error { case timeout }

private final class BrightnessStoreStub: @unchecked Sendable {
    private let initial: UInt8?
    private let lock = NSLock()
    private var persistedValues: [UInt8] = []

    init(stored: UInt8?) {
        initial = stored
    }

    var values: [UInt8] {
        lock.withLock { persistedValues }
    }

    func makeStore() -> ScreenSettingsCoordinator.BrightnessStore {
        let initial = self.initial
        return ScreenSettingsCoordinator.BrightnessStore(
            load: { initial },
            persist: { [self] percent in
                _ = lock.withLock { persistedValues.append(percent) }
            })
    }
}

private enum SettingsSendBehavior: Sendable {
    case none
    case respond(ScreenSettingsResponse)
    case respondThenThrow(ScreenSettingsResponse)
    case fail
}

private enum SettingsTransportError: Error { case sendFailed }

private final class SettingsTransportSpy: ScreenSettingsTransport, @unchecked Sendable {
    /// Like `CDCTransport`, each stream access creates an independent subscription.
    /// The coordinator subscribes on each start. Cancelling a consumer ends only its subscription.
    var settingsResponses: AsyncStream<ScreenSettingsResponse> {
        makeSubscription(&responseSubscribers)
    }
    var connectionStates: AsyncStream<ScreenConnectionState> {
        makeSubscription(&connectionSubscribers)
    }
    private var responseSubscribers: [UUID: AsyncStream<ScreenSettingsResponse>.Continuation] = [:]
    private var connectionSubscribers: [UUID: AsyncStream<ScreenConnectionState>.Continuation] = [:]
    private let lock = NSLock()
    private let sendBehavior: @Sendable (ScreenSettingsCommand, Int) -> SettingsSendBehavior
    private var storedCommands: [ScreenSettingsCommand] = []

    init(
        sendBehavior: @escaping @Sendable (ScreenSettingsCommand, Int) -> SettingsSendBehavior = { _, _ in .none }
    ) {
        self.sendBehavior = sendBehavior
    }

    private func makeSubscription<Element>(
        _ subscribers: inout [UUID: AsyncStream<Element>.Continuation]
    ) -> AsyncStream<Element> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Element.self)
        lock.lock()
        subscribers[id] = continuation
        lock.unlock()
        continuation.onTermination = { [weak self] _ in
            self?.removeSubscriber(id)
        }
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        lock.lock()
        responseSubscribers[id] = nil
        connectionSubscribers[id] = nil
        lock.unlock()
    }

    var commands: [ScreenSettingsCommand] { lock.withLock { storedCommands } }

    func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws {
        let attempt = lock.withLock { () -> Int in
            storedCommands.append(command)
            return storedCommands.count { $0 == command }
        }
        switch sendBehavior(command, attempt) {
        case .none:
            return
        case .respond(let response):
            emitResponse(response)
            try await Task.sleep(for: .milliseconds(10))
        case .respondThenThrow(let response):
            emitResponse(response)
            try await Task.sleep(for: .milliseconds(10))
            throw SettingsTransportError.sendFailed
        case .fail:
            throw SettingsTransportError.sendFailed
        }
    }

    func emitConnection(_ state: ScreenConnectionState) {
        lock.lock()
        let targets = Array(connectionSubscribers.values)
        lock.unlock()
        for continuation in targets { continuation.yield(state) }
    }
    func emitResponse(_ response: ScreenSettingsResponse) {
        lock.lock()
        let targets = Array(responseSubscribers.values)
        lock.unlock()
        for continuation in targets { continuation.yield(response) }
    }

    func waitForCommand(
        count: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> ScreenSettingsCommand {
        guard await eventuallyHolds(sourceLocation: sourceLocation, { self.commands.count >= count }) else {
            throw SettingsTestError.timeout
        }
        return lock.withLock { storedCommands[count - 1] }
    }
}
