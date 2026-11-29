import SwiftUI
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Onboarding composition adapted to the approved 1280 × 800 desktop canvas.
struct OnboardingFlowView: View {
    @ObserveDebugUIHotReload private var uiHotReload
    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }
    @Environment(\.locale) private var interfaceLocale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appServices: AppServices
    @StateObject private var tutorial = DeviceTutorialCoordinator()
    @StateObject private var permissions = OnboardingPermissionMonitor()
    @State private var finishing = false
    @State private var started = false
    @State private var connectionAdmitted = false
    @State private var tutorialAdmitted = false
    @State private var confirmsPermissionSkip = false
    @State private var relaunchGraceEnded = false
    @State private var didRequestScreenRecording = false
    @State private var posturesEntering = true
    @State private var posturesDeparting = false
    @State private var previousStep: DeviceTutorialCoordinator.Step = .preparation
    @State private var collectionPresentationReady = false
    @FocusState private var inputFocused: Bool
    private let store: OnboardingStateStore
    private var isPreview = false
    private let green = Theme.Colors.logoAccent
    init(store: OnboardingStateStore) { self.store = store }
    #if DEBUG
    init(store: OnboardingStateStore, previewStep: DeviceTutorialCoordinator.Step) {
        self.store = store
        isPreview = true
        let coordinator = DeviceTutorialCoordinator()
        coordinator.prepareVisualPreview(step: previewStep)
        _tutorial = StateObject(wrappedValue: coordinator)
        _previousStep = State(initialValue: previewStep)
    }
    #endif
    private var step: DeviceTutorialCoordinator.Step { tutorial.snapshot.step }
    private var leavingPostures: Bool {
        posturesDeparting || (previousStep == .split && step == .statuses)
    }
    private var allPermissions: Bool {
        permissions.microphone == .granted && permissions.accessibilityGranted && permissions.screenRecordingGranted
            && store.screenRecordingGrantedAtLaunch
    }
    private var showsConnection: Bool {
        store.isFirstRun && !isPreview && allPermissions && !connectionAdmitted
    }
    private var showsPermissions: Bool { OnboardingFlowGate.showsPermissions(step: step) }
    /// After the screen-recording relaunch the checkpoint is still `.preparation`
    /// and auto-continue fires within the first polls; keep the permission page
    /// off screen meanwhile. It appears if anything is still missing after the grace.
    private var hidesRelaunchPermissionPage: Bool {
        !isPreview && step == .preparation && store.pendingStep == .permissions && !relaunchGraceEnded
    }
    private var practicePermissions: Bool {
        permissions.microphone == .granted && permissions.accessibilityGranted
    }
    private var deviceReady: Bool {
        let display = appServices.displayCoordinator
        return display.connectionState.phase == .ready && display.tutorialInputAvailable
    }
    private var notice: OnboardingFlowGate.Notice {
        OnboardingFlowGate.notice(step: step, isPreview: isPreview, deviceReady: deviceReady,
            missingPermissions: !practicePermissions || !permissions.screenRecordingGranted)
    }
    /// A quiet one-line reminder; each permission's consequence lives on its card.
    private var missingPermissionsText: String {
        var names: [String] = []
        if permissions.microphone != .granted { names.append(OnboardingCopy.microphone) }
        if !permissions.accessibilityGranted { names.append(OnboardingCopy.accessibility) }
        if !permissions.screenRecordingGranted { names.append(OnboardingCopy.screen) }
        return OnboardingCopy.missingPermissionsSummary(names.joined(separator: "\u{3001}")) // Chinese enumeration comma
    }
    var body: some View {
        Group {
            let _ = interfaceLocale
            GeometryReader { window in
                GeometryReader { geometry in
                    canvas(size: geometry.size)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .overlay(alignment: .top) {
                            #if DEBUG
                            if isPreview {
                                Text("Onboarding Preview · \(Int(window.size.width)) × \(Int(window.size.height)) pt")
                                    .font(.system(size: 10)).foregroundStyle(.gray)
                                    .allowsHitTesting(false)
                            }
                            #endif
                        }
                        .overlayPreferenceValue(OnboardingControllerAnchor.self) { anchors in
                            if anchors.controller != nil, let viewport = anchors.viewport, !showsPermissions, step != .collection, step != .split, step != .complete, !leavingPostures {
                                OnboardingControllerTransition(
                                    viewport: geometry.size,
                                    entersFromSplit: step == .statuses,
                                    reduceMotion: reduceMotion,
                                    step: step, pageName: tutorial.devicePage, focus: tutorial.deviceFocus,
                                    lastListFocus: tutorial.lastListFocus, displayedMotion: presentationMotion
                                )
                                .mask { Path { $0.addRect(geometry[viewport]) } }
                            }
                        }
                }
                .frame(width: OnboardingCanvasLayout.size.width, height: OnboardingCanvasLayout.size.height)
                .scaleEffect(OnboardingCanvasLayout.scale(in: window.size))
                .frame(width: window.size.width, height: window.size.height)
            }
            .background(.black)
            .task {
                tutorial.setPracticeContent(localizedPracticeContent)
                guard !started, !isPreview else { return }
                started = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1500))
                    relaunchGraceEnded = true
                }
                let saved = store.savedTutorial
                let requiresConnection = store.isFirstRun
                await appServices.onboardingVoicePreview.prepareTutorial(tutorial)
                tutorial.finishRequested = { finish(skipped: !tutorial.canCompleteFormally) }
                if !requiresConnection {
                    connectionAdmitted = true
                    admitTutorial(saved)
                }
                permissions.startPolling(showsSettingsGuide: true)
                var nextConnectionCheck = ContinuousClock.now
                while !Task.isCancelled && !finishing {
                    let display = appServices.displayCoordinator
                    let power = appServices.txPowerCoordinator
                    if !connectionAdmitted {
                        if display.connectionState.phase == .ready && ContinuousClock.now >= nextConnectionCheck {
                            await power.load()
                            nextConnectionCheck = ContinuousClock.now.advanced(by: .seconds(5))
                        }
                        guard !Task.isCancelled else { return }
                        if OnboardingFlowGate.connectionConfirmed(
                            state: display.connectionState,
                            hasVerifiedDeviceCommunication: power.hasVerifiedDeviceCommunication
                        ) {
                            connectionAdmitted = true
                        }
                    }
                    if connectionAdmitted && allPermissions && !tutorialAdmitted { admitTutorial(saved) }
                    if step == .preparation && scenePhase == .active {
                        tutorial.continueAfterPermissions(granted: allPermissions, deviceReady: connectionAdmitted)
                    } else if step != .preparation {
                        await appServices.onboardingVoicePreview.pollTutorialDevice()
                        tutorial.setReady(OnboardingFlowGate.practiceReady(step: step, deviceReady: deviceReady,
                            microphone: permissions.microphone == .granted))
                        if display.tutorialBoardAcknowledged { tutorial.acknowledgePracticeBoard() }
                    }
                    try? await Task.sleep(for: [.scroll, .scenarios].contains(step) ? .milliseconds(100) : .milliseconds(500))
                }
            }
            .onChange(of: interfaceLocale) { _ in tutorial.setPracticeContent(localizedPracticeContent) }
            .onChange(of: tutorial.snapshot) { state in
                if tutorialAdmitted && !finishing && !isPreview { store.saveTutorial(state) }
            }
            .onChange(of: step) { next in
                posturesDeparting = previousStep == .split && next == .statuses
                previousStep = next
                posturesEntering = next == .split
                inputFocused = next == .voice
                collectionPresentationReady = false
            }
            .onChange(of: tutorial.replayToken) { _ in
                if step == .collection || step == .split {
                    posturesEntering = step == .split
                    posturesDeparting = false
                }
                collectionPresentationReady = false
            }
            .alert(OnboardingCopy.skipPermissionsTitle, isPresented: $confirmsPermissionSkip) {
                Button(OnboardingCopy.skipPermissionsBack, role: .cancel) {}
                Button(OnboardingCopy.skipPermissionsContinue) { continueFromPreparation() }
            } message: {
                Text(missingPermissionEffects.joined(separator: "\n"))
            }
            .onDisappear {
                tutorial.finishRequested = nil
                permissions.stopPolling()
                if !finishing && !isPreview { Task { await appServices.onboardingVoicePreview.finishTutorial() } }
            }
        }.debugUIHotReloadable()
    }
    @ViewBuilder
    private func canvas(size: CGSize) -> some View {
        if hidesRelaunchPermissionPage {
            Color.black
        } else if !showsPermissions && step == .collection {
            ZStack {
                OnboardingCollectionStage(
                    size: size,
                    isFinished: tutorial.packingFinished,
                    reduceMotion: reduceMotion,
                    isActive: scenePhase == .active,
                    onFinished: { tutorial.markPackingScreenClear() },
                    onLeftAligned: { collectionPresentationReady = true; tutorial.markIntroVisible() }
                )
                .id(tutorial.replayToken)
                if collectionPresentationReady {
                    teachingCanvas(width: size.width)
                }
            }
            .clipped()
        } else {
            teachingCanvas(width: size.width)
                // Keep the first-column anchor, but remove every other visual
                // immediately when its movie starts. No fading or layout shift.
                .opacity(leavingPostures && !showsPermissions ? 0 : 1)
                .transaction { if leavingPostures { $0.animation = nil } }
                .allowsHitTesting(!leavingPostures || showsPermissions)
                .accessibilityHidden(leavingPostures && !showsPermissions)
                .overlayPreferenceValue(OnboardingPostureAnchor.self) { anchor in
                    if let anchor, (posturesEntering && step == .split) || leavingPostures {
                        GeometryReader { geometry in
                            let compact = OnboardingPosturesLayout.productRect(in: geometry[anchor])
                            let expanded = OnboardingPosturesLayout.introRect(in: size)
                            if leavingPostures {
                                OnboardingSplitStage(size: size, reduceMotion: reduceMotion,
                                    isActive: scenePhase == .active, fromProductRect: compact,
                                    onFinished: { posturesDeparting = false })
                                    .id(tutorial.replayToken)
                            } else {
                                OnboardingPostureTransfer(from: expanded, to: compact,
                                    reduceMotion: reduceMotion) {
                                    posturesEntering = false
                                    tutorial.markSplitVisible()
                                }
                            }
                        }.allowsHitTesting(false)
                    }
                }
        }
    }

    private func teachingCanvas(width: CGFloat) -> some View {
        VStack(spacing: n(0)) {
            HStack {
                Image("OnboardingLogo").resizable().scaledToFit().frame(width: n(111), height: n(18.372))
                Spacer()
                InterfaceLanguageMenu()
                Text(OnboardingCopy.gettingStarted).font(font(20)).foregroundStyle(.white.opacity(0.6))
            }.frame(height: n(28)).padding(.top, n(60))
            GeometryReader { contentGeometry in
                Group {
                    if (step == .split || leavingPostures) && !showsPermissions {
                        rightContent
                            .frame(maxWidth: .infinity)
                            .frame(height: contentGeometry.size.height, alignment: .center)
                    } else if step == .complete && !showsPermissions {
                        HStack(alignment: .center, spacing: n(64)) {
                            rightContent
                                .frame(maxWidth: n(440), alignment: .leading)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            deviceArtwork
                                .frame(width: n(540))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        }.frame(height: contentGeometry.size.height)
                    } else if showsPermissions {
                        HStack(alignment: .center, spacing: n(40)) {
                            leftContent
                                .frame(width: (width - n(128)) * 0.51, alignment: .leading)
                                .frame(height: n(560), alignment: .top)
                                .offset(y: n(200))
                            rightContent
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, n(36))
                        .frame(minHeight: contentGeometry.size.height, alignment: .center)

                    } else if step == .collection {
                        HStack(alignment: .center, spacing: n(40)) {
                            leftContent
                                .frame(width: width - n(128 + 40 + 640), alignment: .center)
                                .frame(maxHeight: .infinity, alignment: .center)
                            rightContent
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: contentGeometry.size.height)
                    } else {
                        HStack(alignment: .center, spacing: n(40)) {
                            leftContent
                                .frame(width: width - n(128 + 40 + 640), alignment: .center)
                                .frame(height: n(560), alignment: .center)
                            rightContent
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: n(560), alignment: .top)
                                // Every text-only lesson shares the same L1 title origin.
                                // Software examples keep the higher heading band.
                                .offset(y: hasSoftwareWindow ? 0 : n(200))
                        }
                        // A viewport-derived anchor, independent of each page's text height.
                        .padding(.top, max(n(24), (contentGeometry.size.height - n(560)) / 2))
                        .padding(.bottom, n(24))
                        .frame(minHeight: contentGeometry.size.height, alignment: .top)
                    }
                }
                    .transformAnchorPreference(key: OnboardingControllerAnchor.self, value: .bounds) { anchors, viewport in
                        anchors.viewport = viewport
                    }
            }
            Text(notice == .missingPermissions ? missingPermissionsText : OnboardingCopy.reconnect)
                .font(font(14)).foregroundStyle(notice == .missingPermissions ? Theme.Colors.textMuted : green)
                .lineLimit(1)
                .opacity(notice == .none ? 0 : 1)
                .accessibilityHidden(notice == .none)
                .frame(height: n(28)).padding(.bottom, n(12))
            HStack(spacing: n(32)) {
                Button { goBack() } label: {
                    HStack(spacing: n(8)) {
                        Image(systemName: "chevron.left").font(.system(size: 10))
                        Text(OnboardingCopy.back)
                    }
                }
                .buttonStyle(.svText)
                .disabled(showsPermissions || !tutorial.canGoBack)
                Spacer()
                if step != .complete {
                    if !isPreview {
                        Button(OnboardingCopy.skip) { finish(skipped: true) }.buttonStyle(.svText)
                    }
                    Button { goForward() } label: {
                        HStack(spacing: n(8)) {
                            Text(OnboardingCopy.next)
                            Image(systemName: "chevron.right").font(.system(size: 10))
                        }
                    }
                    .buttonStyle(.svText)
                    .disabled(!canGoForward)
                    .help(OnboardingCopy.next)
                }
            }.font(font(20)).foregroundStyle(Color(hex: 0xE8EEF1).opacity(0.6))
                .frame(height: n(28)).disabled(finishing)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(hex: 0x2E2E2E))
                    Rectangle().fill(green).frame(width: geometry.size.width * Double(max(1, progressNumber)) / 9)
                }
            }.frame(height: n(2)).padding(.top, n(26)).padding(.bottom, n(30))
        }.padding(.horizontal, n(64)).foregroundStyle(Color(hex: 0xE8EEF1))
    }
    private var canGoForward: Bool { OnboardingFlowGate.canGoForward(step: step, isPreview: isPreview) }
    private func goForward() {
        guard canGoForward else { return }
        #if DEBUG
        if isPreview { tutorial.advanceVisualPreview(); return }
        #endif
        if step == .preparation {
            if missingPermissionEffects.isEmpty { continueFromPreparation() }
            else { confirmsPermissionSkip = true }
        } else {
            tutorial.advanceManually()
        }
    }
    private func continueFromPreparation() {
        admitTutorial(store.savedTutorial)
        tutorial.continueFromPreparation()
    }
    /// Consequences are explained only when the user chooses to continue without them.
    private var missingPermissionEffects: [String] {
        var effects: [String] = []
        if permissions.microphone != .granted { effects.append(OnboardingCopy.microphoneOff) }
        if !permissions.accessibilityGranted { effects.append(OnboardingCopy.accessibilityOff) }
        if !permissions.screenRecordingGranted { effects.append(OnboardingCopy.screenOff) }
        return effects
    }
    /// Resumes a saved checkpoint once. A checkpoint still at `.preparation`
    /// leaves the page to the explicit/automatic continue paths.
    private func admitTutorial(_ saved: DeviceTutorialCoordinator.Snapshot?) {
        guard !tutorialAdmitted else { return }
        tutorialAdmitted = true
        if let saved { tutorial.restore(saved) }
    }
    private func goBack() {
        #if DEBUG
        if isPreview {
            let previous = step.rawValue - 1
            if let target = DeviceTutorialCoordinator.Step(rawValue: previous), target != .preparation {
                tutorial.prepareVisualPreview(step: target)
            }
            return
        }
        #endif
        tutorial.back()
    }

    @ViewBuilder private var leftContent: some View {
        if showsPermissions {
            VStack(alignment: .leading, spacing: n(36)) {
                heading(showsConnection ? OnboardingCopy.connectionTitle : (permissions.screenRecordingGranted && !store.screenRecordingGrantedAtLaunch ? CreatorCopy.restartTitle : OnboardingCopy.prepareTitle),
                    showsConnection ? OnboardingCopy.connectDevice : OnboardingCopy.prepareSubtitle)
                if store.isFirstRun && !isPreview && !connectionAdmitted {
                    OnboardingConnectionHint(device: appServices.displayCoordinator, power: appServices.txPowerCoordinator)
                        .font(font(20))
                } else {
                    Text(OnboardingCopy.autoContinue).font(font(20)).foregroundStyle(green)
                }
            }
        } else if step == .complete {
            deviceArtwork
        } else if step == .collection {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: OnboardingIntroLayout.videoSize.height)
                .accessibilityLabel(OnboardingCopy.collectionTitle)
        } else {
            Color.clear
                .frame(width: OnboardingControllerLayout.displaySize.width, height: OnboardingControllerLayout.displaySize.height)
                .anchorPreference(key: OnboardingControllerAnchor.self, value: .bounds) { OnboardingLayoutAnchors(controller: $0) }
                .accessibilityLabel(action)
        }
    }

    @ViewBuilder private var rightContent: some View {
        if showsConnection { deviceArtwork }
        else if showsPermissions { permissionCards }
        else if step == .split || leavingPostures { posturesContent }
        else if step == .complete {
            VStack(alignment: .leading, spacing: n(24)) {
                OnboardingTeachingHeading(title: OnboardingCopy.readyTitle, subtitle: OnboardingCopy.readySubtitle,
                    action: OnboardingCopy.startUsingHint)
                Text(OnboardingCopy.capabilities).font(font(18, weight: "Light"))
                primary(OnboardingCopy.openApp, disabled: isPreview) {
                    finish(skipped: !tutorial.canCompleteFormally)
                }
            }
        } else if step == .collection {
            sixStatesPanel(continueWithButton2: true)
        } else if step == .statuses {
            keysPanel
        } else {
            VStack(alignment: .leading, spacing: hasSoftwareWindow ? OnboardingMockLayout.sectionSpacing : n(20)) {
                instructionHeading
                if step == .request {
                    if tutorial.clarificationPhase == .priority {
                        Text(OnboardingCopy.freshnessRule).font(font(18, weight: "Light"))
                        Text(OnboardingCopy.focusRule).font(font(16)).foregroundStyle(.white.opacity(0.6))
                    }
                } else if step == .scenarios {
                    scenarioGuidance
                    OnboardingScenarioPreview(index: tutorial.snapshot.scenarioIndex)
                } else {
                    Group {
                        if presentsVoiceComposer { conversation }
                        else if step == .openConversation && tutorial.snapshot.hostConversationOpened != true {
                            // Keep this hardware instruction in the centered title band.
                            // Mount the app conversation only after DETAIL requests it.
                            EmptyView()
                        }
                        else if step == .scroll || step == .result {
                            EmptyView()
                        }
                        else {
                            OnboardingKeyText.text(step == .select ? CreatorCopy.practiceReturn(sessionTitle: practiceCard.title) : CreatorCopy.practiceContinue, iconSize: n(20))
                                .font(font(20, weight: "Light"))
                                .foregroundStyle(.white.opacity(0.6))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.padding(.top, hasSoftwareWindow || step == .scroll ? 0 : n(24))
                }
            }
        }
    }

    /// The only page that labels the keys; lessons refer back to them by name and glyph.
    private var keysPanel: some View {
        VStack(alignment: .leading, spacing: n(20)) {
            OnboardingTeachingHeading(title: OnboardingCopy.keysTitle, subtitle: OnboardingCopy.keysSubtitle,
                action: OnboardingCopy.learningConfirm)
            VStack(alignment: .leading, spacing: n(14)) {
                ForEach([OnboardingCopy.captureHint, OnboardingCopy.sendHint, OnboardingCopy.cancelOrUndoHint], id: \.self) { line in
                    OnboardingKeyText.text(line, iconSize: n(20)).font(font(16, weight: "Medium"))
                        .foregroundStyle(.white.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var posturesContent: some View {
        VStack(spacing: n(28)) {
            VStack(spacing: n(16)) {
                OnboardingUsagePosturesView.directionHeading.font(font(48, weight: "Medium"))
                    .frame(height: n(56))
                Text(CreatorCopy.directionHint).font(font(24, weight: "Light"))
                    .frame(height: n(56))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            OnboardingUsagePosturesView(hidesFirstProduct: posturesEntering || leavingPostures)
            OnboardingKeyText.text(OnboardingCopy.learningConfirm, iconSize: n(20))
                .font(font(16)).foregroundStyle(green)
        }
    }

    private var instructionHeading: some View {
        OnboardingTeachingHeading(
            eyebrow: presentsVoiceComposer ? CreatorCopy.voiceEyebrow : (step == .select ? CreatorCopy.chooseEyebrow : OnboardingCopy.reviewContext),
            title: presentsVoiceComposer ? voiceTitle : (step == .scenarios ? OnboardingCopy.scenariosTitle : instructionTitle),
            subtitle: presentsVoiceComposer ? voiceHint : (step == .scenarios ? OnboardingCopy.scenariosSubtitle : instructionSubtitle),
            action: hasSoftwareWindow && step != .result ? "" : action,
            containsWindow: hasSoftwareWindow
        )
        .background(alignment: .topLeading) {
            if step == .request && tutorial.clarificationPhase == .answer {
                OnboardingClarificationInput(tutorial: tutorial)
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
    }

    private var voiceTitle: String {
        if tutorial.snapshot.failure { return CreatorCopy.voiceFailedTitle }
        if appServices.recording.isRecordingFlowActive { return OnboardingCopy.recordingTitle }
        if tutorial.isHoldingResponse { return OnboardingCopy.resultTitle }
        if appServices.recording.isBusyWithoutStopAction { return CreatorCopy.voiceProcessing }
        if !tutorial.snapshot.draft.isEmpty { return CreatorCopy.voiceRefinedTitle }
        return OnboardingCopy.voiceTitle
    }
    private var voiceHint: String {
        if tutorial.snapshot.failure { return OnboardingCopy.voiceRetry }
        if appServices.recording.isRecordingFlowActive { return OnboardingCopy.recordingSubtitle }
        if tutorial.isHoldingResponse { return OnboardingCopy.voiceSubmittedHint }
        if appServices.recording.isBusyWithoutStopAction { return CreatorCopy.voiceProcessingHint }
        return tutorial.snapshot.draft.isEmpty ? OnboardingCopy.voiceSubtitle : CreatorCopy.voiceRefinedHint
    }

    // Mount the final composer layout immediately on host-open. Native focus
    // advances the lesson without replacing the mock window or its NSTextView.
    private var presentsVoiceComposer: Bool {
        step == .voice || (step == .openConversation && tutorial.snapshot.hostConversationOpened == true)
    }

    private var hasSoftwareWindow: Bool {
        if step == .openConversation { return tutorial.snapshot.hostConversationOpened == true }
        return [.voice, .scenarios].contains(step)
    }

    private var deviceArtwork: some View {
        let bounds = OnboardingMotionGeometry.collectionBounds
        let scale = OnboardingIntroLayout.videoSize.width / OnboardingMotionGeometry.sourceSize.width
        return OnboardingMotionView(resource: "collection", paused: true, crop: bounds, loops: false, pinToEnd: true)
            .frame(width: bounds.width * scale, height: bounds.height * scale)
            .allowsHitTesting(false)
    }

    private var permissionCards: some View {
        VStack(spacing: n(24)) {
            permissionCard(OnboardingCopy.microphone, OnboardingCopy.microphoneHint, granted: permissions.microphone == .granted) {
                if permissions.microphone == .denied { permissions.openMicrophoneSettings() } else { permissions.requestMicrophone() }
            }
            permissionCard(OnboardingCopy.accessibility, OnboardingCopy.accessibilityHint, granted: permissions.accessibilityGranted) {
                if store.accessibilityPrompted { permissions.openAccessibilitySettings() }
                else { store.markAccessibilityPrompted(); permissions.requestAccessibility() }
            }
            permissionCard(OnboardingCopy.screen, OnboardingCopy.screenHint, granted: permissions.screenRecordingGranted) {
                if didRequestScreenRecording {
                    permissions.openScreenRecordingSettings()
                } else {
                    if step != .preparation || store.savedTutorial == nil {
                        store.saveTutorial(tutorial.snapshot)
                    }
                    store.setPendingStep(.permissions)
                    didRequestScreenRecording = true
                    permissions.requestScreenRecording()
                }
            }
            if permissions.screenRecordingGranted && !store.screenRecordingGrantedAtLaunch {
                Button(L10n.AppOnboarding.onboardingPermissionsScreenRecordingRestart) {
                    guard !isPreview, let shell = ApplicationShell.current else { return }
                    if step != .preparation || store.savedTutorial == nil {
                        store.saveTutorial(tutorial.snapshot)
                    }
                    store.setPendingStep(.permissions)
                    AppRelauncher.relaunchAndQuit(shell: shell)
                }.buttonStyle(.svText).foregroundStyle(green)
            }
        }
    }
    private func permissionCard(_ title: String, _ hint: String, granted: Bool,
                                action: @escaping () -> Void) -> some View {
        HStack(spacing: n(24)) {
            VStack(alignment: .leading, spacing: n(8)) {
                Text(title).font(font(28, weight: "Medium"))
                Text(hint).font(font(18.2, weight: "Light"))
            }
            Spacer()
            Button(granted ? OnboardingCopy.enabled : OnboardingCopy.enable, action: action)
                .font(font(16, weight: "Bold")).buttonStyle(OnboardingGlowButtonStyle(capsule: true, completed: granted))
                .frame(width: n(120), height: n(42)).disabled(granted)
        }.disabled(isPreview).padding(.horizontal, n(49)).frame(height: n(126)).background(Color(hex: 0x111111), in: RoundedRectangle(cornerRadius: n(20)))
    }
    private var localizedPracticeContent: OnboardingPracticeContent {
        .init(title: OnboardingCopy.practiceTitle, prompt: OnboardingCopy.practiceContextPrompt,
              context: OnboardingCopy.practiceContext, suggestedPrompt: OnboardingCopy.suggestedPrompt,
              received: OnboardingCopy.practiceReceived, confirmed: OnboardingCopy.practiceConfirmed,
              waitingTitle: OnboardingCopy.waitingTitle, waitingPrompt: OnboardingCopy.waitingPrompt,
              waitingContext: OnboardingCopy.waitingContext,
              clarificationOptions: [OnboardingCopy.clarificationEmpty, OnboardingCopy.clarificationFailure,
                                     OnboardingCopy.clarificationBoth])
    }
    private var practiceCard: TaskCardSnapshot { tutorial.board.cards[1] }
    private var scenarioGuidance: some View {
        VStack(alignment: .leading, spacing: OnboardingMockLayout.hintSpacing) {
            HStack(spacing: n(20)) {
                ForEach(0..<3) { index in
                    Button([OnboardingCopy.email, OnboardingCopy.document, OnboardingCopy.chat][index]) { tutorial.selectScenario(index) }
                        .buttonStyle(.svText).foregroundStyle(index == tutorial.snapshot.scenarioIndex ? green : .white.opacity(0.6))
                }
                Spacer(minLength: n(12))
                OnboardingKeyText.text(OnboardingCopy.finishExamplesHint, iconSize: n(18))
                    .font(font(14)).foregroundStyle(green)
                    .fixedSize(horizontal: true, vertical: false)
            }.font(font(16)).frame(height: OnboardingMockLayout.hintRowHeight)
            Text([OnboardingCopy.emailText, OnboardingCopy.documentText, OnboardingCopy.chatText][tutorial.snapshot.scenarioIndex])
                .font(font(18, weight: "Light"))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: OnboardingMockLayout.scenarioGuidanceHeight, alignment: .topLeading)
    }

    private var voiceGuidance: some View {
        VStack(alignment: .leading, spacing: OnboardingMockLayout.hintSpacing) {
            hardwareHint("Dictate", OnboardingCopy.captureHint,
                emphasis: tutorial.voiceExercise != .submit, uniform: true)
            hardwareHint("Send", OnboardingCopy.sendHint,
                emphasis: tutorial.voiceExercise == .submit, uniform: true)
            hardwareHint("Cancel", OnboardingCopy.cancelOrUndoHint, emphasis: false, uniform: true)
            Text(OnboardingCopy.suggestedPromptLabel + ": “" + tutorial.practiceContent.suggestedPrompt + "”")
                .font(font(14)).foregroundStyle(.white.opacity(0.72))
                .lineLimit(2).frame(height: OnboardingMockLayout.promptHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: OnboardingMockLayout.guidanceHeight, alignment: .topLeading)
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: OnboardingMockLayout.sectionSpacing) {
            voiceGuidance
            VStack(alignment: .leading, spacing: 0) {
                OnboardingCodexPreview(
                    conversationTitle: practiceCard.title,
                    recording: appServices.recording.isRecordingFlowActive,
                    processing: appServices.recording.isBusyWithoutStopAction && !tutorial.isHoldingResponse
                ) {
                    OnboardingPracticeInput(tutorial: tutorial, editable: step == .voice && !tutorial.isHoldingResponse,
                        text: tutorial.snapshot.draft, requestFocus: true, usesLightSurface: true)
                }
                let failureMessage = tutorial.snapshot.failure
                    ? (appServices.recording.failureMessage.map(L10n.resolve) ?? OnboardingCopy.voiceRetry) : ""
                // Same footer band as the software example caption: the window
                // never moves when a recording error appears or clears.
                Text(failureMessage).font(font(14)).foregroundStyle(Theme.Colors.error)
                    .lineLimit(2).help(failureMessage).accessibilityLabel(failureMessage)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: OnboardingMockLayout.footerHeight, alignment: .center)
                    .opacity(tutorial.snapshot.failure ? 1 : 0)
                    .accessibilityHidden(!tutorial.snapshot.failure)
            }
        }
    }
    @ViewBuilder
    private func hardwareHint(_ icon: String, _ text: String, emphasis: Bool, uniform: Bool = false) -> some View {
        if !uniform {
            OnboardingActionHint(text: text)
        } else {
            OnboardingKeyText.text(text, iconSize: n(20)).font(font(16, weight: "Medium"))
                .foregroundStyle(.white.opacity(emphasis ? 0.95 : 0.6)).lineLimit(2)
            .frame(minHeight: OnboardingMockLayout.hintRowHeight, alignment: .leading)
        }
    }
    private func heading(_ title: String, _ subtitle: String) -> some View {
        OnboardingTeachingHeading(title: title, subtitle: subtitle)
    }
    private func primary(_ title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action).font(font(22, weight: "Bold"))
            .buttonStyle(OnboardingGlowButtonStyle())
            .frame(width: n(step == .complete ? 223 : 199), height: n(54)).disabled(disabled)
    }
    private func font(_ size: CGFloat, weight: String = "Regular") -> Font { Typography.onboarding(size: size, weight: weight == "Light" ? .light : weight == "Medium" ? .medium : weight == "Bold" ? .bold : .regular) }
    private var progressNumber: Int {
        if showsPermissions { return 0 }
        return [0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9][step.rawValue]
    }
    private var presentationMotion: String? {
        if step == .voice, appServices.recording.isBusyWithoutStopAction { return nil }
        // The packaged scroll clip contains down then up in one continuous loop.
        // Use it for both context browsing and clarification option selection.
        if step == .scenarios { return "result" } // Packaged left/right demonstration.
        return tutorial.teachingMotion
    }
    private var action: String {
        if [.select, .detail, .scroll].contains(step), tutorial.teachingMotion == nil { return "" }
        if tutorial.awaitsConfirmationReply { return OnboardingCopy.submittedFeedback }
        if step == .split { return OnboardingCopy.button2 }
        if step == .statuses { return OnboardingCopy.learningConfirm }
        if step == .result { return OnboardingCopy.confirmHint }
        if step == .request && tutorial.clarificationPhase == .answer && !tutorial.isRecoveringPath {
            return OnboardingCopy.clarificationHint
        }
        switch tutorial.teachingMotion {
        case "left": return OnboardingCopy.left
        case "up": return OnboardingCopy.up
        case "down": return OnboardingCopy.down
        case "scroll": return OnboardingCopy.upDown
        case "button1": return OnboardingCopy.button1
        case "button2": return OnboardingCopy.button2
        case "button3": return OnboardingCopy.motionCancel
        default: return OnboardingCopy.right
        }
    }
    private var instructionTitle: String {
        switch step {
        case .select:
            return tutorial.teachingMotion == "right" ? OnboardingCopy.detailTitle : OnboardingCopy.selectTitle
        case .detail: return OnboardingCopy.detailTitle
        case .scroll:
            switch tutorial.teachingMotion {
            case "left": return OnboardingCopy.returnToPracticeTitle
            case "up", "down": return OnboardingCopy.selectTitle
            case "right": return OnboardingCopy.detailTitle
            case "scroll": return OnboardingCopy.scrollTitle
            default: return OnboardingCopy.detailTitle
            }
        case .openConversation: return OnboardingCopy.openTitle
        case .result:
            return tutorial.snapshot.confirmedRequest ? OnboardingCopy.clarificationResultTitle : OnboardingCopy.clarificationTitle
        case .request:
            switch tutorial.clarificationPhase {
            case .returnToList: return OnboardingCopy.returnListTitle
            case .priority: return OnboardingCopy.waitingPriorityTitle
            case .answer: return OnboardingCopy.clarificationTitle
            }
        default: return OnboardingCopy.resultTitle
        }
    }
    private var instructionSubtitle: String {
        if tutorial.isAwaitingPracticeConfirmation { return "" }
        if [.detail, .scroll].contains(step), tutorial.teachingMotion == nil { return "" }
        // Recovery/navigation instructions must describe the same action as the
        // cue and movie, even when the user has returned to the device list.
        if step == .openConversation, !tutorial.devicePage.lowercased().contains("detail"),
           ["up", "down", "right"].contains(tutorial.teachingMotion) {
            // The title still asks to open the conversation; the device is on the list.
            return OnboardingCopy.openFromListSubtitle(sessionTitle: practiceCard.title)
        }
        if [.select, .detail, .scroll, .openConversation].contains(step) {
            switch tutorial.teachingMotion {
            case "left": return OnboardingCopy.returnListSubtitle(sessionTitle: practiceCard.title)
            case "up", "down": return OnboardingCopy.selectSubtitle(sessionTitle: practiceCard.title)
            case "right" where !tutorial.devicePage.lowercased().contains("detail"):
                return OnboardingCopy.detailSubtitle(sessionTitle: practiceCard.title)
            default: break
            }
        }
        switch step {
        case .select: return OnboardingCopy.selectSubtitle(sessionTitle: practiceCard.title)
        case .detail: return OnboardingCopy.detailSubtitle(sessionTitle: practiceCard.title)
        case .scroll: return OnboardingCopy.scrollSubtitle
        case .openConversation: return OnboardingCopy.openSubtitle(sessionTitle: practiceCard.title)
        case .request:
            if tutorial.isRecoveringPath {
                let title = tutorial.board.cards[0].title
                switch tutorial.teachingMotion {
                case "left": return OnboardingCopy.returnListSubtitle(sessionTitle: title)
                case "up", "down": return OnboardingCopy.selectSubtitle(sessionTitle: title)
                default: break
                }
            }
            switch tutorial.clarificationPhase {
            case .returnToList: return OnboardingCopy.returnListSubtitle(sessionTitle: tutorial.board.cards[0].title)
            case .priority: return OnboardingCopy.waitingPrioritySubtitle(sessionTitle: tutorial.board.cards[0].title)
            case .answer: return OnboardingCopy.clarificationSubtitle
            }
        default:
            return tutorial.snapshot.confirmedRequest
                ? OnboardingCopy.resultSubtitle(sessionTitle: tutorial.board.cards[0].title)
                : OnboardingCopy.resultBrowseSubtitle(sessionTitle: tutorial.board.cards[0].title)
        }
    }
    @ViewBuilder
    private func sixStatesPanel(continueWithButton2: Bool) -> some View {
        VStack(alignment: .leading, spacing: n(20)) {
            OnboardingTeachingHeading(title: OnboardingCopy.statusTitle, subtitle: OnboardingCopy.statusSubtitle,
                action: continueWithButton2 ? OnboardingCopy.learningConfirm : OnboardingCopy.statusAction)
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], alignment: .leading, spacing: n(24)) {
                ForEach(["WAITING", "READY", "WORKING", "ERROR", "UNKNOWN", "IDLE"], id: \.self) { state in
                    HStack(spacing: n(10)) {
                        boardStatusLamp(state)
                        Text(state).font(font(18, weight: "Bold")).foregroundStyle(boardStatusColor(state))
                    }
                }
            }
        }
    }
    private func boardStatusColor(_ state: String) -> Color {
        switch state {
        case "WAITING": return Theme.Colors.boardWaiting
        case "READY", "DONE": return Theme.Colors.boardReady
        case "WORKING": return Theme.Colors.boardWorking
        case "ERROR": return Theme.Colors.boardError
        case "UNKNOWN": return Theme.Colors.boardUnknown
        default: return Theme.Colors.boardIdle
        }
    }
    private func boardStatusLamp(_ state: String) -> some View {
        let glow: Color = {
            switch state {
            case "WAITING": return Theme.Colors.boardWaiting
            case "READY", "DONE": return Theme.Colors.boardReadyLamp
            case "WORKING": return Theme.Colors.boardWorking
            case "ERROR": return Theme.Colors.boardError
            default: return Theme.Colors.boardNeutralLamp
            }
        }()
        return ZStack {
            Circle().fill(glow.opacity(0.85)).frame(width: n(16), height: n(16)).blur(radius: n(5))
            Circle().fill(Color.white.opacity(0.9)).frame(width: n(6), height: n(6)).blur(radius: n(1.2))
        }
        .frame(width: n(16), height: n(16))
    }
    private func finish(skipped: Bool) {
        guard !finishing, !isPreview else { return }
        guard skipped || tutorial.canCompleteFormally else { return }
        finishing = true
        Task {
            await appServices.onboardingVoicePreview.finishTutorial()
            store.finishTutorial(skipped: skipped)
        }
    }
}
