import Foundation
import SlashVibeDomain

public enum DisplayPage: String, Sendable, Equatable, Codable, CaseIterable {
    case glance
    case direct
    case tokens
    case fault
}

/// The host's knowledge of the screen-side connection: the link phase, and whether the host app treats this link as usable.
public struct DisplayConnectionSnapshot: Sendable, Equatable, Codable {
    public var phase: ScreenConnectionPhase
    public var hostConnected: Bool

    public init(
        phase: ScreenConnectionPhase = .disconnected,
        hostConnected: Bool = false
    ) {
        self.phase = phase
        self.hostConnected = hostConnected
    }
}

public struct DisplayPageSnapshot: Sendable, Equatable, Codable {
    public var active: DisplayPage
    public var preferred: DisplayPage

    public init(
        active: DisplayPage = .glance,
        preferred: DisplayPage = .glance
    ) {
        self.active = active
        self.preferred = preferred
    }
}

public struct DisplaySelectionSnapshot: Sendable, Equatable, Codable {
    public var selectedTaskCardID: String?
    public var selectedTokenProvider: AgentProvider?
    public var isGlobalBrowseMode: Bool

    public init(
        selectedTaskCardID: String? = nil,
        selectedTokenProvider: AgentProvider? = nil,
        isGlobalBrowseMode: Bool = false
    ) {
        self.selectedTaskCardID = selectedTaskCardID
        self.selectedTokenProvider = selectedTokenProvider
        self.isGlobalBrowseMode = isGlobalBrowseMode
    }
}

public struct DisplayAudioSnapshot: Sendable, Equatable, Codable {
    public var isPushToTalkActive: Bool
    public var waveform: AudioWaveformSnapshot?

    public init(
        isPushToTalkActive: Bool = false,
        waveform: AudioWaveformSnapshot? = nil
    ) {
        self.isPushToTalkActive = isPushToTalkActive
        self.waveform = waveform
    }
}

public struct DisplayState: Sendable, Equatable, Codable {
    public var connection: DisplayConnectionSnapshot
    public var page: DisplayPageSnapshot
    public var selection: DisplaySelectionSnapshot
    public var audio: DisplayAudioSnapshot
    public var fault: DisplayFaultSnapshot?
    public var snapshot: DisplaySnapshot?

    public init(
        connection: DisplayConnectionSnapshot = DisplayConnectionSnapshot(),
        page: DisplayPageSnapshot = DisplayPageSnapshot(),
        selection: DisplaySelectionSnapshot = DisplaySelectionSnapshot(),
        audio: DisplayAudioSnapshot = DisplayAudioSnapshot(),
        fault: DisplayFaultSnapshot? = nil,
        snapshot: DisplaySnapshot? = nil
    ) {
        self.connection = connection
        self.page = page
        self.selection = selection
        self.audio = audio
        self.fault = fault
        self.snapshot = snapshot
    }
}
