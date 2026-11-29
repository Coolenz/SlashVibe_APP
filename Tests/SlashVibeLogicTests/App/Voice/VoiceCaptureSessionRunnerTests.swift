import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@Suite("VoiceCaptureSessionRunner", .serialized)
@MainActor
struct VoiceCaptureSessionRunnerTests {
    @Test(arguments: [TranscriptDeliveryOutcome.pasted, .copiedToClipboard])
    func completionMessageDistinguishesConfirmedPasteFromClipboard(outcome: TranscriptDeliveryOutcome) async throws {
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        await publisher.setOutcome(outcome)
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, publisher: publisher,
            minimumRecordingDuration: .zero, delegate: delegate)
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.final(text: "retained text", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }
        #expect(delegate.lastSnapshot?.userMessage?.key == (outcome == .pasted ? "voice.outcome.pasted" : "voice.outcome.copied"))
        #expect(delegate.completions.last?.outcome == outcome)
    }

    @Test
    func clipboardWriteFailureNeverCommitsDeliverySuccess() async throws {
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        await publisher.setOutcome(.clipboardWriteFailed)
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, publisher: publisher,
            minimumRecordingDuration: .zero, delegate: delegate)
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.final(text: "retained text", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.clipboardWriteFailed")
        #expect(delegate.completions.last?.failure == .internalError)
        #expect(delegate.completions.last?.outcome == nil)
    }

    @Test
    func recordedDurationNotSessionWallClockDrivesTooShortDiscard() async throws {
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            publisher: publisher,
            minimumRecordingDuration: .seconds(1),
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        // The recording duration is frozen at keyUp; the settlement wall clock being pushed past the threshold by the wrap-up round trip must not let it through.
        try await Task.sleep(for: .milliseconds(1_200))

        starter.client.emit(.final(text: "hello", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }

        #expect(delegate.completions.last?.kind == .discardedTooShort)
        #expect(delegate.completions.last?.recordingDuration != nil)
        let published = await publisher.snapshot()
        #expect(published.isEmpty)
    }

    @Test
    func deliveredCompletionCarriesRecordingDuration() async throws {
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            publisher: publisher,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.final(text: "hello", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }

        // teardown clears the capture line; completion must obtain the recording duration before settlement.
        let completion = try #require(delegate.completions.last)
        let recordingDuration = try #require(completion.recordingDuration)
        #expect(recordingDuration >= 0)
        #expect(recordingDuration <= completion.sessionDuration)
    }

    // MARK: - Trigger semantics







    // MARK: - Boundaries




    @Test
    func polishedTextIsDeliveredWhenPolishEnabled() async throws {
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            publisher: publisher,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.final(text: "raw text", secondPass: nil))
        starter.client.emit(.polishDone(polished: "polished text", changed: true, status: .ok, errorCode: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }

        let published = await publisher.snapshot()
        #expect(published == ["polished text"])
        #expect(delegate.completions.last?.result?.original == "raw text")
        #expect(delegate.completions.last?.result?.polished == "polished text")
        #expect(delegate.completions.last?.result?.polishChanged == true)
        #expect(delegate.completions.last?.result?.polishStatus == .ok)
        #expect(delegate.completions.last?.outcome == .pasted)
    }

    /// When OCR completes after session.start, context.polish only resends the captured data (scene/appName/screenLines).
    /// The style tier is at the polish layer (session-level config, frozen by the server handshake) — carried by the start frame, so the resend need not carry it again.

    /// Two decoupled channels: once AX parsing completes → context.asr is sent immediately (without waiting for OCR, extracting words early and injecting them into the
    /// second-pass vocabulary); sceneContext still waits for both sources (no context.polish at this stage). Once OCR arrives,
    /// the merged delivery (AX prefix + OCR suffix) is sent, and context.asr is not resent (at most once).

    /// Geometric cross-source dedup (scene-routing.md "Cross-source dedup"): an AX line-level rect spatially overlapping an OCR sub-line rect →
    /// the duplicate OCR sub-line is removed and unique sub-lines are kept; the delivered array and the DEBUG snapshot share one source (single-point cache in refreshMergedContext).
    @Test
    func spatialDedupAppliesOnceForDeliveryAndDebug() async throws {
        let starter = MockSpeechSessionStarter()
        let ocrCapturer = DeferredScreenLineCapturer()
        let axCapturer = DeferredAISceneCapturer()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(polishScenes: [Scene.ai.rawValue]),
            settings: VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000,
                                         useAXApplicationContext: true, useScreenOCRContext: true),
            sceneClassifier: FixedAISceneClassifier(), sceneCapturer: axCapturer,
            screenLineCapturer: ocrCapturer, minimumRecordingDuration: .zero, delegate: delegate
        )
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        let axRect = HostScreenRect(x: 400, y: 100, width: 400, height: 20)
        let ax = HostScreenTextContext(
            lines: ["I will check the client's display logic and confirm the remaining usage"],
            lineRects: [axRect]
        )
        let hitRect = HostScreenRect(x: 410, y: 102, width: 380, height: 16)
        let missRect = HostScreenRect(x: 400, y: 500, width: 400, height: 16)
        let ocr = HostScreenLinesCaptureResult.captured(HostScreenLineSnapshot(
            lines: ["Completely different text in the same-region OCR line\nUnique-region line main.swift"],
            lineRects: [[hitRect, missRect]],
            capturedAt: Date()
        ))
        await axCapturer.resolve(ax)
        try await eventually { starter.client.asrContexts.count == 1 }
        await ocrCapturer.resolve(ocr)
        try await eventually { starter.client.contextUpdates.count == 1 }
        #expect(starter.client.asrContexts == [ax.lines])
        #expect(starter.client.contextUpdates.first?.screenLines == ax.lines + ["Unique-region line main.swift"])
        await runner.cancel()
    }

    // The old filteredContextUsesSameLinesForDeliveryAndDebug (fuzzy dedup timing version) was deleted along with
    // ScreenContextDeduplication; above is the geometric-version equivalent re-pin.

    /// AX final state empty (capture has no lines) → OCR lines fall back into context.asr (within the budget); the sceneContext
    /// merged delivery is unaffected (an empty AX prefix degrades to pure OCR lines).
    @Test
    func axEmptyFallsBackToOCRLinesForASRContext() async throws {
        let starter = MockSpeechSessionStarter()
        let screenLineCapturer = DeferredScreenLineCapturer()
        let aiSceneCapturer = DeferredAISceneCapturer()
        let delegate = MockVoiceSessionRunnerDelegate()
        let settings = VoiceInputSettings(
            polishEnabled: true,
            language: nil,
            sampleRate: 16_000,
            useAXApplicationContext: true,
            useScreenOCRContext: true
        )
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(polishScenes: [Scene.ai.rawValue]),
            settings: settings,
            sceneClassifier: FixedAISceneClassifier(),
            sceneCapturer: aiSceneCapturer,
            screenLineCapturer: screenLineCapturer,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }

        // AX parsing is empty: no AX lines, the fallback silently waits for OCR (neither channel has any delivery)
        await aiSceneCapturer.resolve(nil)
        #expect(starter.client.asrContexts.isEmpty)
        #expect(starter.client.contextUpdates.isEmpty)

        await screenLineCapturer.resolve(.captured(HostScreenLineSnapshot(
            lines: ["OCR fallback line"],
            capturedAt: Date(timeIntervalSince1970: 1)
        )))
        try await eventually { starter.client.asrContexts.count == 1 }
        #expect(starter.client.asrContexts.first == ["OCR fallback line"])
        try await eventually { starter.client.contextUpdates.count == 1 }
        #expect(starter.client.contextUpdates.first?.screenLines == ["OCR fallback line"])
        await runner.cancel()
    }

    /// OCR exceeds the fallback budget (counted from capture start) → context.asr is not sent (second pass has no context);
    /// the sceneContext merged delivery is unaffected by the budget and is sent as usual.
    @Test
    func ocrFallbackBeyondBudgetSkipsASRContextButStillDeliversSceneContext() async throws {
        let starter = MockSpeechSessionStarter()
        let screenLineCapturer = DeferredScreenLineCapturer()
        let aiSceneCapturer = DeferredAISceneCapturer()
        let delegate = MockVoiceSessionRunnerDelegate()
        let settings = VoiceInputSettings(
            polishEnabled: true,
            language: nil,
            sampleRate: 16_000,
            useAXApplicationContext: true,
            useScreenOCRContext: true
        )
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(polishScenes: [Scene.ai.rawValue]),
            settings: settings,
            sceneClassifier: FixedAISceneClassifier(),
            sceneCapturer: aiSceneCapturer,
            screenLineCapturer: screenLineCapturer,
            minimumRecordingDuration: .zero,
            asrContextFallbackBudget: .milliseconds(50),
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await aiSceneCapturer.resolve(nil)
        // The budget anchor is the capture start time: wait for it to expire before releasing the OCR result
        try await Task.sleep(for: .milliseconds(150))

        await screenLineCapturer.resolve(.captured(HostScreenLineSnapshot(
            lines: ["Over-budget OCR line"],
            capturedAt: Date(timeIntervalSince1970: 1)
        )))
        try await eventually { starter.client.contextUpdates.count == 1 }
        #expect(starter.client.contextUpdates.first?.screenLines == ["Over-budget OCR line"])
        #expect(starter.client.asrContexts.isEmpty)
        await runner.cancel()
    }

    /// OCR lines that land after key-up but within the budget are still resent to context.asr (short-session fallback window);
    /// sceneContext delivery keeps the key-up cutoff (droppedAfterKeyUp, context.polish is not sent).

    /// Authorization decoupling: polish off (sceneContext not sent) does not affect AX capture and context.asr —
    /// second-pass recognition is an ASR capability, independent of polish authorization. OCR capture is decoupled from the polish chain: with polish off the screenshot is still taken
    /// (feeding the context.asr fallback judgment; no fallback when AX has lines), and sceneContext still sends nothing.
    @Test
    func asrContextSentEvenWhenPolishDisabled() async throws {
        let starter = MockSpeechSessionStarter()
        let screenLineCapturer = DeferredScreenLineCapturer()
        let aiSceneCapturer = DeferredAISceneCapturer()
        let delegate = MockVoiceSessionRunnerDelegate()
        let settings = VoiceInputSettings(
            polishEnabled: false,
            language: nil,
            sampleRate: 16_000,
            useAXApplicationContext: true,
            useScreenOCRContext: true
        )
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(polishScenes: [Scene.ai.rawValue]),
            settings: settings,
            sceneClassifier: FixedAISceneClassifier(),
            sceneCapturer: aiSceneCapturer,
            screenLineCapturer: screenLineCapturer,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }

        let request = try #require(starter.startRequests.first)
        #expect(request.polish == nil)
        #expect(request.sceneContext == nil)

        await aiSceneCapturer.resolve(HostScreenTextContext(lines: ["AX line of the polish-off session"]))
        try await eventually { starter.client.asrContexts.count == 1 }
        #expect(starter.client.asrContexts.first == ["AX line of the polish-off session"])
        // OCR capture is decoupled from the polish chain: it starts even with polish off (context.asr was already delivered from AX lines, no fallback)
        let captureDeadline = Date().addingTimeInterval(2)
        while Date() < captureDeadline, await screenLineCapturer.captureCallCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await screenLineCapturer.captureCallCount == 1)
        await screenLineCapturer.resolve(.unavailable(.captureFailed))
        #expect(starter.client.contextUpdates.isEmpty)
        await runner.cancel()
    }

    /// All-scene capture (no AI special case): non-AI scenes (email) likewise start OCR and deliver the merged
    /// screenLines — the server accepts sceneContext for non-AI scenes, and word extraction / prompt consumption open up as scenes are tuned.
    /// AX switch off = AX final state empty → OCR lines also fall back into context.asr.
    @Test
    func nonAiSceneRunsOCRCaptureAndDeliversScreenLines() async throws {
        let starter = MockSpeechSessionStarter()
        let screenLineCapturer = DeferredScreenLineCapturer()
        let delegate = MockVoiceSessionRunnerDelegate()
        let settings = VoiceInputSettings(
            polishEnabled: true,
            language: nil,
            sampleRate: 16_000,
            useAXApplicationContext: false,
            useScreenOCRContext: true
        )
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(polishScenes: [Scene.email.rawValue]),
            settings: settings,
            sceneClassifier: FixedSceneClassifier(scene: .email, appName: "Mail"),
            sceneCapturer: ImmediateAISceneCapturer(),
            screenLineCapturer: screenLineCapturer,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        // eventually only accepts synchronous predicates; actor counts are polled manually
        let captureDeadline = Date().addingTimeInterval(2)
        while Date() < captureDeadline, await screenLineCapturer.captureCallCount == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await screenLineCapturer.captureCallCount == 1)

        await screenLineCapturer.resolve(.captured(HostScreenLineSnapshot(
            lines: ["Email body line"],
            capturedAt: Date(timeIntervalSince1970: 1)
        )))
        try await eventually { starter.client.contextUpdates.count == 1 }
        let update = try #require(starter.client.contextUpdates.first)
        #expect(update.scene == .email)
        #expect(update.screenLines == ["Email body line"])
        // AX switch off = AX final state empty → OCR lines fall back into context.asr (within the budget)
        try await eventually { starter.client.asrContexts.count == 1 }
        #expect(starter.client.asrContexts.first == ["Email body line"])
        await runner.cancel()
    }

    /// Single-source degradation applies equally to "switch off": OCR off + AX on = OCR synthesizes the featureDisabled
    /// final state, the AX lines alone become screenLines and are sent (same semantics as the degraded path for capture failure);
    /// context.asr is still delivered independently as usual.
    @Test
    func ocrDisabledDeliversAXOnlySceneContextAndASRContext() async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let settings = VoiceInputSettings(
            polishEnabled: true,
            language: nil,
            sampleRate: 16_000,
            useAXApplicationContext: true,
            useScreenOCRContext: false
        )
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(polishScenes: [Scene.ai.rawValue]),
            settings: settings,
            sceneClassifier: FixedAISceneClassifier(),
            sceneCapturer: ImmediateAISceneCapturer(axLines: ["AX line"]),
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        // AX parses instantly + OCR off (final state synthesized) → both sources are complete before the start frame is built,
        // and the AX-only lines are merged into the start frame's sceneContext (first-priority channel, no context.polish)
        #expect(starter.startRequests.first?.sceneContext?.screenLines == ["AX line"])
        try await eventually { starter.client.asrContexts.count == 1 }
        #expect(starter.client.asrContexts.first == ["AX line"])
        #expect(starter.client.contextUpdates.isEmpty)
        await runner.cancel()
    }

    @Test
    func polishFailureDeliversRawTextAndEmptyStateMessage() async throws {
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            publisher: publisher,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.final(text: "raw text", secondPass: nil))
        // Polish failure fallback: polished == original, status == .failed
        starter.client.emit(.polishDone(polished: "raw text", changed: false, status: .failed, errorCode: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }

        let published = await publisher.snapshot()
        #expect(published == ["raw text"])
        #expect(delegate.completions.last?.result?.polishChanged == false)
        #expect(delegate.completions.last?.result?.polishStatus == .failed)
        // Failure notice: the user can perceive "polish failed, original text used"
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.outcome.pastedPolishFailed")
    }

    /// sessionId goes through the client retention path (opened is consumed at the starter handshake, which the event loop cannot see):
    /// completion.serverSessionID must come from client.serverSessionID().
    @Test
    func serverSessionIDComesFromClientRetention() async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )
        starter.client.serverSessionIDToReport = "sid-retained"

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.handleKeyUp()
        starter.client.emit(.final(text: "text", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { delegate.lastSnapshot?.state == .idle }

        #expect(delegate.completions.last?.serverSessionID == "sid-retained")
    }

    // MARK: - Error paths

    @Test
    func noSpeechErrorSurfacesSpecificMessage() async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        starter.client.emit(.error(code: "WS_NO_SPEECH", message: "no speech detected", fatal: true))

        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.noAudioInput")
        #expect(delegate.completions.last?.failure == .server(code: "WS_NO_SPEECH", message: "no speech detected"))
    }

    @Test
    func nonFatalAudioIdleKeepsSessionAndShowsHint() async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        starter.client.emit(.error(code: "WS_AUDIO_IDLE", message: "audio idle", fatal: false))

        try await eventually { delegate.lastSnapshot?.state == .recording }
        try await eventually { delegate.lastSnapshot?.userMessage?.key == "voice.hint.audioIdle" }
    }

    @Test
    func microphonePermissionDeniedFailsSession() async throws {
        let audio = MockAudioInputSource()
        audio.permissionStatus = .denied
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(audioInputSource: audio, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)

        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "microphonePermissionRequired")
        #expect(delegate.completions.last?.failure == .permissionDenied)
    }

    @Test
    func preparesHardwareAudioRouteBeforePermissionGate() async throws {
        let audio = MockRoutableAudioInputSource()
        audio.permissionStatus = .denied
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(audioInputSource: audio, delegate: delegate)

        await runner.handleKeyDown(source: .screen)

        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(audio.preparedSources == [.screen])
        #expect(audio.startCallCount == 0)
    }


    /// A caps failure is a class-B marker: recording is not interrupted and no prompt is shown; settlement happens only when the user stops.
    /// Network unavailable and the bad-auth message "has credentials but was rejected" each give their own terminal state when stopped.
    @Test(arguments: [CapabilitiesFailure.network, .sessionInvalidated])
    func capabilitiesFailureMarksQuietlyAndSettlesAtStop(failure: CapabilitiesFailure) async throws {
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(capabilitiesError: failure.error, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)

        try await eventually { delegate.lastSnapshot?.state == .preparing }
        try await Task.sleep(for: .milliseconds(50))
        #expect(delegate.lastSnapshot?.state == .preparing)
        #expect(delegate.completions.isEmpty)

        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == failure.messageKey)
        #expect(delegate.completions.last?.failure == failure.completionFailure)
    }

    @Test
    func startFailureMarksUntilStop() async throws {
        let starter = MockSpeechSessionStarter(startError: SpeechSessionStartError.connectionFailed)
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)

        // Class B marker: connection failure does not interrupt recording (the session stays in connecting, silent)
        try await eventually { delegate.lastSnapshot?.state == .connecting }
        try await Task.sleep(for: .milliseconds(50))
        #expect(delegate.completions.isEmpty)

        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.internal")
    }

    // MARK: - Class A preflight (locally determined fact: fail immediately without starting the microphone)

    /// Network interface precheck: unsatisfied = locally certain there is no network, fail on key down and do not open the mic; notReady (the monitor has no verdict yet)
    /// is let through — a false kill costs more than a missed one, and a real outage is caught by the class-B fallback.
    @Test(arguments: [NetworkPreflight.unsatisfied, .notReady])
    func networkInterfacePreflightOnlyBlocksUnsatisfied(probe: NetworkPreflight) async throws {
        let audio = MockAudioInputSource()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            audioInputSource: audio,
            networkInterfaceStatus: MockNetworkInterfaceStatusSource(result: probe.status),
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)

        switch probe {
        case .unsatisfied:
            try await eventually { delegate.lastSnapshot?.state == .failed }
            #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.networkUnavailable")
            #expect(audio.startCallCount == 0)
        case .notReady:
            try await eventually { delegate.lastSnapshot?.state == .recording }
            #expect(audio.startCallCount == 1)
            await runner.cancel()
        }
    }

    /// capture-settlement.md "Failure classification" class A: the official cloud is selected but there are no local credentials; pressing fails immediately with a prompt, without starting the microphone.
    @Test
    func missingLocalCredentialsFailsWithLoginGuide() async throws {
        let auth = MockAuthTokenSource(token: nil, localCredentialsPresent: false)
        let audio = MockAudioInputSource()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            audioInputSource: audio,
            authTokenProvider: auth,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)

        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.signInOrConnectSpeech")
        #expect(delegate.completions.last?.failure == .loginRequired)
        #expect(audio.startCallCount == 0)
    }

    // MARK: - Timeouts

    /// The opened wait budget shares a source with caps: the starter waits as long as the server delivers (no longer a client constant).
    @Test
    func handshakeWaitFlowsFromCapabilities() async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        var timeouts = TestFixtures.defaultTimeouts
        timeouts.handshake = .seconds(4)
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: TestFixtures.speechCapabilities(timeouts: timeouts),
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }

        #expect(starter.handshakeTimeouts == [.seconds(4)])
        await runner.cancel()
    }



    /// Dead-link probe (hint signal): no probing when the path disappears during recording (class B silent semantics unchanged);
    /// persistent unsatisfied during finalizing (two confirmations) → settle early as network unavailable, without waiting out the full
    /// settle budget.
    @Test
    func linkProbeSettlesFinalizingEarlyButLeavesRecordingQuiet() async throws {
        let starter = MockSpeechSessionStarter()
        let network = MockNetworkInterfaceStatusSource(result: .success(.satisfied))
        let clock = ManualSleepClock()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            sleepClock: clock,
            minimumRecordingDuration: .zero,
            networkInterfaceStatus: network,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }

        // Path disappears during recording: the probe is not armed, recording continues, no settlement
        network.result = .success(.unsatisfied)
        await clock.advance(duration: .seconds(1))
        await clock.advance(duration: .seconds(1))
        try await Task.sleep(for: .milliseconds(30))
        #expect(delegate.lastSnapshot?.state == .recording)
        #expect(delegate.completions.isEmpty)

        // Stop enters finalizing: the probe is armed, and after two polling confirmations it settles as network unavailable
        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .finalizing }
        try await eventuallyAsync { await clock.requestedDurations.filter { $0 == .seconds(1) }.count >= 1 }
        await clock.advance(duration: .seconds(1))
        try await eventuallyAsync { await clock.requestedDurations.filter { $0 == .seconds(1) }.count >= 2 }
        await clock.advance(duration: .seconds(1))
        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.networkUnavailable")
        #expect(delegate.completions.last?.failure == .networkUnavailable)
    }

    /// finalize frame send budget: WS send has no timeout on a dead link (URLSessionWebSocketTask ignores
    /// timeoutInterval), so a hung send is hard-aborted by the 5s client budget and settled as connection failure.
    @Test
    func finalizeSendTimeoutSettlesAsConnectionFailure() async throws {
        let starter = MockSpeechSessionStarter()
        starter.client.finalizeHangs = true
        let clock = ManualSleepClock()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(starter: starter, sleepClock: clock, delegate: delegate)

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        // The stop pipeline would hang on the finalize send: in production the watchdog task unlocks it interleaved on the MainActor,
        // and the test must spawn stop as an independent task, otherwise the line waiting for handleKeyUp to return would block the clock.
        let stop = Task { await runner.handleKeyUp() }
        try await eventually { delegate.lastSnapshot?.state == .finalizing }
        try await eventually { starter.client.finalizeCallCount == 1 }

        await clock.advance(duration: .seconds(5))
        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.internal")
        #expect(delegate.completions.last?.failure == .connectionFailed)
        _ = await stop.value
    }

    /// A hung pump drain (send stuck chunk by chunk on a dead link, the finalize frame cannot be sent out) is covered by the settle whole-run budget
    /// as a fallback: armed upon entering finalizing, attributed to connection failure rather than recognition timeout.
    @Test
    func drainHangOnDeadLinkIsBoundedBySettleBudget() async throws {
        let starter = MockSpeechSessionStarter()
        starter.client.sendHangs = true
        let audio = MockAudioInputSource()
        let clock = ManualSleepClock()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            audioInputSource: audio,
            starter: starter,
            sleepClock: clock,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        audio.emit(AudioChunk(data: Data(repeating: 0x33, count: 3_200), format: .deepgramLinear16, sequenceNumber: 0))
        try await eventually { starter.client.sentPCM.count == 1 }

        // Same as above: the drain hangs on the pump send, and the clock can only advance after stop is spawned as an independent task.
        let stop = Task { await runner.handleKeyUp() }
        try await eventually { delegate.lastSnapshot?.state == .finalizing }
        try await eventuallyAsync { await clock.requestedDurations.contains(.seconds(50)) }
        await clock.advance(duration: .seconds(50))
        try await eventually { delegate.lastSnapshot?.state == .failed }
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.internal")
        #expect(delegate.completions.last?.failure == .connectionFailed)
        #expect(starter.client.finalizeCallCount == 0)
        _ = await stop.value
    }

    /// Selected ASR / polish model: use the selected item if caps knows it; otherwise (delisted, stale value) fall back to the caps default.
    @Test(arguments: [ModelSelection.explicit, .unknownFallsBackToDefaults])
    func selectedModelsUseCapabilitiesOrDefaults(selection: ModelSelection) async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: twoAsrProviderCapabilities(),
            settings: selection.settings,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }

        let request = starter.startRequests.first
        #expect(request?.model == selection.expectedASRModel)
        #expect(request?.polish?.provider == TestFixtures.Fake.polishProviderName)
        #expect(request?.polish?.model == selection.expectedPolishModel)
        await runner.cancel()
    }

    /// Hotwords: trim whitespace, deduplicate (case-insensitive), then truncate to the selected provider's limit; limit 0 = unsupported, send an empty list.
    @Test(arguments: [HotWordsCase.normalized, .cappedByProvider, .unsupportedByProvider])
    func hotWordsNormalizeAndRespectSelectedProviderCap(row: HotWordsCase) async throws {
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            capabilities: row.caps,
            hotWords: row.hotWords,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }

        #expect(starter.startRequests.first?.hotWords == row.expected)
        await runner.cancel()
    }
}

/// Two ASR provider groups + two polish models: explicit selection and delisted fallback both land on the same caps.
private func twoAsrProviderCapabilities() -> SpeechCapabilities {
    SpeechCapabilities(
        asrProviders: [
            ASRProviderCapability(
                name: TestFixtures.Fake.asrProviderName, models: [TestFixtures.Fake.asrModelName], languages: ["zh", "en"],
                maxHotWords: 100, maxHotWordItemChars: 30, maxHotWordChars: 10_000,
                sampleRates: [16_000], maxSessionSeconds: 300
            ),
            ASRProviderCapability(
                name: TestFixtures.Fake.asrProviderNameB, models: [TestFixtures.Fake.asrModelNameB], languages: ["zh", "en"],
                maxHotWords: 500, maxHotWordItemChars: 30, maxHotWordChars: 0,
                sampleRates: [16_000], maxSessionSeconds: 300
            ),
        ],
        polishProviders: [
            PolishProviderCapability(
                name: TestFixtures.Fake.polishProviderName,
                models: [TestFixtures.Fake.polishModelName, TestFixtures.Fake.polishModelNameB]
            )
        ],
        timeouts: TestFixtures.defaultTimeouts
    )
}

/// The two class-B inputs of a caps failure: network unavailable / session invalidated. Terminal copy and completion attribution are each pinned.
enum CapabilitiesFailure: Sendable {
    case network
    case sessionInvalidated

    var error: Error {
        switch self {
        case .network:
            return URLError(.notConnectedToInternet)
        case .sessionInvalidated:
            return AuthTokenError.sessionInvalidated(code: "AUTH_REFRESH_INVALID")
        }
    }

    var messageKey: String {
        switch self {
        case .network:
            return "voice.error.networkUnavailable"
        case .sessionInvalidated:
            return "voice.error.requiresLogin"
        }
    }

    var completionFailure: SpeechFailure {
        switch self {
        case .network:
            return .networkUnavailable
        case .sessionInvalidated:
            return .server(code: "AUTH_REFRESH_INVALID", message: "AUTH_REFRESH_INVALID")
        }
    }
}

/// The two inputs of the network interface precheck.
enum NetworkPreflight: Sendable {
    case unsatisfied
    case notReady

    var status: Result<NetworkInterfaceStatus, Error> {
        switch self {
        case .unsatisfied:
            return .success(.unsatisfied)
        case .notReady:
            return .failure(NetworkInterfaceStatusError.notReady)
        }
    }
}

/// The two inputs of model selection: explicit selection within caps / a delisted value falling back to the default.
enum ModelSelection: Sendable {
    case explicit
    case unknownFallsBackToDefaults

    var settings: VoiceInputSettings {
        switch self {
        case .explicit:
            return VoiceInputSettings(
                polishEnabled: true,
                language: nil,
                sampleRate: 16_000,
                asrModel: TestFixtures.Fake.asrModelNameB,
                polishModel: TestFixtures.Fake.polishModelNameB
            )
        case .unknownFallsBackToDefaults:
            return VoiceInputSettings(
                polishEnabled: true,
                language: nil,
                sampleRate: 16_000,
                asrModel: "removed-model",
                polishModel: "removed-polish-model"
            )
        }
    }

    var expectedASRModel: String {
        switch self {
        case .explicit:
            return TestFixtures.Fake.asrModelNameB
        case .unknownFallsBackToDefaults:
            return TestFixtures.Fake.asrModelName
        }
    }

    var expectedPolishModel: String {
        switch self {
        case .explicit:
            return TestFixtures.Fake.polishModelNameB
        case .unknownFallsBackToDefaults:
            return TestFixtures.Fake.polishModelName
        }
    }
}

/// Three hotword rows: normalization (default caps), truncation to the provider limit, provider unsupported.
enum HotWordsCase: Sendable {
    case normalized
    case cappedByProvider
    case unsupportedByProvider

    var caps: SpeechCapabilities {
        switch self {
        case .normalized:
            return TestFixtures.speechCapabilities()
        case .cappedByProvider:
            // The second provider has a higher limit: truncation must follow the selected provider (the first), not the global maximum.
            return SpeechCapabilities(
                asrProviders: [
                    Self.asrProvider(maxHotWords: 2),
                    Self.asrProvider(name: TestFixtures.Fake.asrProviderNameB, model: TestFixtures.Fake.asrModelNameB, maxHotWords: 500),
                ],
                polishProviders: [],
                timeouts: TestFixtures.defaultTimeouts
            )
        case .unsupportedByProvider:
            return SpeechCapabilities(
                asrProviders: [Self.asrProvider(maxHotWords: 0)],
                polishProviders: [],
                timeouts: TestFixtures.defaultTimeouts
            )
        }
    }

    var hotWords: [String] {
        switch self {
        case .normalized:
            return ["  SlashVibe  ", "\u{65CB}\u{94AE}", "slashvibe"]
        case .cappedByProvider:
            return ["one", "two", "three"]
        case .unsupportedByProvider:
            return ["one", "two"]
        }
    }

    var expected: [String] {
        switch self {
        case .normalized:
            return ["SlashVibe", "\u{65CB}\u{94AE}"]
        case .cappedByProvider:
            return ["one", "two"]
        case .unsupportedByProvider:
            return []
        }
    }

    private static func asrProvider(
        name: String = TestFixtures.Fake.asrProviderName,
        model: String = TestFixtures.Fake.asrModelName,
        maxHotWords: Int
    ) -> ASRProviderCapability {
        ASRProviderCapability(
            name: name, models: [model], languages: ["zh", "en"],
            maxHotWords: maxHotWords, maxHotWordItemChars: 30, maxHotWordChars: 10_000,
            sampleRates: [16_000], maxSessionSeconds: 300
        )
    }
}

private struct FixedAISceneClassifier: SceneClassifier {
    func classify(identity: AppIdentity) async -> SceneClassification {
        SceneClassification(
            scene: .ai,
            matchedBy: .bundleId,
            matchedPattern: identity.bundleId,
            appName: "AI App"
        )
    }
}

/// A fixed scene classifier (for all-scene capture tests: non-AI scenes such as email).
private struct FixedSceneClassifier: SceneClassifier {
    let scene: Scene
    let appName: String

    init(scene: Scene, appName: String) {
        self.scene = scene
        self.appName = appName
    }

    func classify(identity: AppIdentity) async -> SceneClassification {
        SceneClassification(
            scene: scene,
            matchedBy: .bundleId,
            matchedPattern: identity.bundleId,
            appName: appName
        )
    }
}

private struct ImmediateAISceneCapturer: SceneEnvironmentSource {
    /// The AX lines produced by captureScreenContext; empty = capture-failure semantics (returns nil, consistent with the original stand-in).
    let axLines: [String]

    init(axLines: [String] = []) {
        self.axLines = axLines
    }

    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity {
        AppIdentity(bundleId: "com.example.ai")
    }

    func captureScreenContext() async -> HostScreenTextContext? {
        guard !axLines.isEmpty else { return nil }
        return HostScreenTextContext(lines: axLines)
    }
}

/// An AI-scene stand-in whose AX capture can be unlocked with a delay: captureScreenContext hangs until resolve
/// (buffering semantics aligned with DeferredScreenLineCapturer), for the delivery timing tests to control the AX completion point.
actor DeferredAISceneCapturer: SceneEnvironmentSource {
    private var buffered: HostScreenTextContext?
    private var continuation: CheckedContinuation<HostScreenTextContext?, Never>?

    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity {
        AppIdentity(bundleId: "com.example.ai")
    }

    func captureScreenContext() async -> HostScreenTextContext? {
        if let buffered {
            self.buffered = nil
            return buffered
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    /// Pass nil = AX capture empty final state (captureScreenContext returns nil, same semantics as a capture failure).
    func resolve(_ context: HostScreenTextContext?) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: context)
        } else {
            buffered = context
        }
    }
}

actor DeferredScreenLineCapturer: HostScreenLineSource {
    private(set) var captureCallCount = 0
    private var bufferedResult: HostScreenLinesCaptureResult?
    private var continuation: CheckedContinuation<HostScreenLinesCaptureResult, Never>?

    func captureLines() async -> HostScreenLinesCaptureResult {
        captureCallCount += 1
        if let bufferedResult {
            self.bufferedResult = nil
            return bufferedResult
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ result: HostScreenLinesCaptureResult) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: result)
        } else {
            bufferedResult = result
        }
    }
}

@MainActor
private func eventually(
    timeout: TimeInterval = 2,
    pollInterval: TimeInterval = 0.005,
    condition: @escaping () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return
        }
        try await Task.sleep(for: .seconds(pollInterval))
    }
    Issue.record("Condition not met before timeout")
}


@MainActor
private func eventuallyAsync(
    timeout: TimeInterval = 2,
    pollInterval: TimeInterval = 0.005,
    condition: @escaping () async -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() {
            return
        }
        try await Task.sleep(for: .seconds(pollInterval))
    }
    Issue.record("Condition not met before timeout")
}
