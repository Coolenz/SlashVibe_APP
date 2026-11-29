import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct DisplayProjectionInput: Sendable, Equatable {
    public var preferredPage: DisplayPage
    public var selectedTokenProvider: AgentProvider?
    public var endpointStatus: DeviceEndpointStatus?
    public var taskBoard: TaskBoardSnapshot
    public var voiceState: DisplayVoiceActivity
    public var audioLevelWindow: [AudioLevelSample]

    public init(
        preferredPage: DisplayPage = .glance,
        selectedTokenProvider: AgentProvider? = nil,
        endpointStatus: DeviceEndpointStatus? = nil,
        taskBoard: TaskBoardSnapshot = TaskBoardSnapshot(),
        voiceState: DisplayVoiceActivity,
        audioLevelWindow: [AudioLevelSample]
    ) {
        self.preferredPage = preferredPage
        self.selectedTokenProvider = selectedTokenProvider
        self.endpointStatus = endpointStatus
        self.taskBoard = taskBoard
        self.voiceState = voiceState
        self.audioLevelWindow = audioLevelWindow
    }
}

public struct DisplayProjectionOutput: Sendable, Equatable {
    public var displayState: DisplayState
    public var snapshot: DisplaySnapshot

    public init(
        displayState: DisplayState,
        snapshot: DisplaySnapshot
    ) {
        self.displayState = displayState
        self.snapshot = snapshot
    }
}

public protocol DisplayProjector: Sendable {
    func project(
        sequence: UInt64,
        input: DisplayProjectionInput,
        generatedAt: Date
    ) -> DisplayProjectionOutput

    func effectivePage(for input: DisplayProjectionInput) -> DisplayPage
    func makeTokenAuditSnapshot(from input: DisplayProjectionInput) -> TokenAuditSnapshot?
    func makeFaultSnapshot(from input: DisplayProjectionInput) -> DisplayFaultSnapshot?
}

public struct DefaultDisplayProjector: DisplayProjector, Sendable {
    public init() {}

    public func project(
        sequence: UInt64,
        input: DisplayProjectionInput,
        generatedAt: Date
    ) -> DisplayProjectionOutput {
        let preferredPage = input.preferredPage
        let effectivePage = effectivePage(for: input)
        let waveform = makeWaveformSnapshot(from: input, generatedAt: generatedAt)
        let tokenAudit = makeTokenAuditSnapshot(from: input)
        let fault = makeFaultSnapshot(from: input)
        let mode = snapshotMode(effectivePage: effectivePage, taskBoard: input.taskBoard, fault: fault)

        let snapshot = DisplaySnapshot(
            sequence: sequence,
            mode: mode,
            taskBoard: mode == .multiTaskBoard || mode == .blank ? input.taskBoard : nil,
            tokenAudit: tokenAuditPayload(for: mode, tokenAudit: tokenAudit),
            waveform: waveform,
            fault: faultPayload(for: mode, fault: fault),
            generatedAt: generatedAt
        )

        let displayState = DisplayState(
            connection: makeConnectionSnapshot(from: input),
            page: DisplayPageSnapshot(active: effectivePage, preferred: preferredPage),
            selection: DisplaySelectionSnapshot(
                selectedTaskCardID: input.taskBoard.selectedCardID,
                selectedTokenProvider: tokenAudit?.providers.first(where: \.isSelected)?.provider,
                isGlobalBrowseMode: false
            ),
            audio: DisplayAudioSnapshot(
                isPushToTalkActive: input.voiceState == .preparing
                    || input.voiceState == .connecting
                    || input.voiceState == .recording
                    || input.voiceState == .finalizing,
                waveform: waveform
            ),
            fault: fault,
            snapshot: snapshot
        )

        return DisplayProjectionOutput(
            displayState: displayState,
            snapshot: snapshot
        )
    }

    public func effectivePage(for input: DisplayProjectionInput) -> DisplayPage {
        input.endpointStatus == .failed || input.endpointStatus == .degraded
            ? .fault
            : input.preferredPage
    }

    public func makeTokenAuditSnapshot(from input: DisplayProjectionInput) -> TokenAuditSnapshot? {
        // Token audit was fed by the retired agent-monitor provider summaries;
        // re-wire from the new chain before restoring this view.
        nil
    }

    public func makeFaultSnapshot(from input: DisplayProjectionInput) -> DisplayFaultSnapshot? {
        if input.endpointStatus == .failed || input.endpointStatus == .degraded {
            return DisplayFaultSnapshot(
                severity: 2,
                isRecoverable: true,
                title: "Display link degraded",
                detail: "Embedded display transport needs recovery before the screen can trust live host state."
            )
        }

        return nil
    }

    private func makeConnectionSnapshot(from input: DisplayProjectionInput) -> DisplayConnectionSnapshot {
        DisplayConnectionSnapshot(
            phase: Self.connectionPhase(for: input.endpointStatus),
            hostConnected: input.endpointStatus == .ready
        )
    }

    static func connectionPhase(
        for status: DeviceEndpointStatus?
    ) -> ScreenConnectionPhase {
        switch status {
        case .none, .some(.disconnected): .disconnected
        case .some(.connecting): .connecting
        case .some(.ready): .ready
        case .some(.degraded): .degraded
        case .some(.failed): .failed
        }
    }

    private func makeWaveformSnapshot(
        from input: DisplayProjectionInput,
        generatedAt: Date
    ) -> AudioWaveformSnapshot {
        let bars = input.audioLevelWindow.suffix(32).map { sample in
            UInt8(max(0, min(100, Int(sample.level * 100))))
        }
        let peak = UInt8(max(0, min(100, Int((input.audioLevelWindow.map(\.peak).max() ?? 0) * 100))))
        return AudioWaveformSnapshot(
            levelBars: bars,
            peak: peak,
            recordingState: Self.screenRecordingState(for: input.voiceState),
            subtitle: "",
            capturedAt: generatedAt,
            taskID: nil,
            provider: input.selectedTokenProvider,
            taskTitle: nil,
            transcriptText: ""
        )
    }

    private static func screenRecordingState(
        for voiceState: DisplayVoiceActivity
    ) -> String {
        switch voiceState {
        case .idle:
            "idle"
        case .preparing, .connecting:
            "listening"
        case .recording:
            "recording"
        case .finalizing:
            "finalizing"
        case .failed:
            "failed"
        }
    }

    private func snapshotMode(
        effectivePage: DisplayPage,
        taskBoard: TaskBoardSnapshot,
        fault: DisplayFaultSnapshot?
    ) -> DisplayMode {
        switch effectivePage {
        case .glance:
            return taskBoard.cards.isEmpty ? .blank : .multiTaskBoard
        case .direct:
            return .audioWaveform
        case .tokens:
            return .tokenAudit
        case .fault:
            return fault == nil ? .recovery : .fault
        }
    }

    private func tokenAuditPayload(
        for mode: DisplayMode,
        tokenAudit: TokenAuditSnapshot?
    ) -> TokenAuditSnapshot? {
        mode == .tokenAudit ? tokenAudit : nil
    }

    private func faultPayload(
        for mode: DisplayMode,
        fault: DisplayFaultSnapshot?
    ) -> DisplayFaultSnapshot? {
        switch mode {
        case .booting, .error, .fault, .recovery:
            return fault ?? DisplayFaultSnapshot(
                severity: 1,
                isRecoverable: true,
                title: "Recovery ready",
                detail: "Screen control is waiting for the next healthy host snapshot."
            )
        case .multiTaskBoard, .audioWaveform, .blank, .tokenAudit:
            return nil
        }
    }
}
