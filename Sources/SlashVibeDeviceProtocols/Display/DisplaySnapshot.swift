import Foundation

public enum DisplayMode: String, Sendable, Equatable, Codable {
    case multiTaskBoard
    case audioWaveform
    case blank
    case booting
    case error
    case tokenAudit
    case fault
    case recovery
}

public enum ScreenTransportKind: String, Sendable, Equatable, Codable {
    case loopback
    case fileDump
    case hid
    case cdc
    case unknown
}

public enum ScreenConnectionPhase: String, Sendable, Equatable, Codable {
    case disconnected
    case discovering
    case connecting
    case ready
    case degraded
    case failed
}

public enum ScreenInputEventKind: String, Sendable, Equatable, Codable {
    case rotateNext
    case rotatePrevious
    case pressPrimary
    case pressSecondary
    case dismissSelected
    case pushToTalkPressed
    case pushToTalkReleased
    case switchBoardNext
    case switchBoardPrevious
}

public enum ScreenPhysicalInputKind: String, Sendable, Equatable, Codable {
    case key1Down
    case key1Up
    case key2Down
    case key2Up
    case key3Down
    case key3Up
}

/// Joystick direction reported by the device: the high nibble above the low four bits of key positions.
public enum ScreenJoystickDirection: UInt8, Sendable, Equatable, Codable {
    case center = 0
    case left
    case right
    case up
    case down
}

/// One direction change of the joystick: the new direction, and the sampling time of this input state.
public struct ScreenJoystickChange: Sendable, Equatable, Codable {
    public let direction: ScreenJoystickDirection
    public let sampleMilliseconds: UInt32

    public init(direction: ScreenJoystickDirection, sampleMilliseconds: UInt32) {
        self.direction = direction
        self.sampleMilliseconds = sampleMilliseconds
    }
}

/// One press or release of a controller key.
public struct ScreenInputEvent: Sendable, Equatable, Codable {
    public let kind: ScreenPhysicalInputKind
    /// Sequence number of the key edge, incremented within one connection generation by the device runtime and wrapping within 256.
    /// Two adjacent events of the same key necessarily differ, and key handling uses this to recognize a new press.
    public let sequence: UInt8
    /// The sampling time the device assigned to this input state.
    public let sampleMilliseconds: UInt32
    /// The task the device bound to this press. Present only for KEY1 presses with a task target.
    public let target: USBInputReport.Target?
    /// The dictation candidate provided by this KEY1 press when focus is on the Other option.
    public let otherCandidate: USBInputReport.OtherCandidate?

    public init(
        kind: ScreenPhysicalInputKind,
        sequence: UInt8,
        sampleMilliseconds: UInt32,
        target: USBInputReport.Target? = nil,
        otherCandidate: USBInputReport.OtherCandidate? = nil
    ) {
        self.kind = kind
        self.sequence = sequence
        self.sampleMilliseconds = sampleMilliseconds
        self.target = target
        self.otherCandidate = otherCandidate
    }
}

public enum ScreenPacketKind: String, Sendable, Equatable, Codable {
    case hello
    case displaySnapshotFrame
    case ping
    case requestDeviceStatus
    case setDisplayBrightness
    case goodbye
}

public struct DisplayFaultSnapshot: Sendable, Equatable, Codable {
    public var severity: Int
    public var isRecoverable: Bool
    public var title: String
    public var detail: String

    public init(
        severity: Int = 1,
        isRecoverable: Bool = true,
        title: String = "",
        detail: String = ""
    ) {
        self.severity = max(0, min(255, severity))
        self.isRecoverable = isRecoverable
        self.title = title
        self.detail = detail
    }
}

public struct DisplaySnapshot: Sendable, Equatable, Codable {
    public var sequence: UInt64
    public var mode: DisplayMode
    public var taskBoard: TaskBoardSnapshot?
    public var tokenAudit: TokenAuditSnapshot?
    public var tokenMetrics: TokenMetricsSnapshot?
    public var waveform: AudioWaveformSnapshot?
    public var fault: DisplayFaultSnapshot?
    public var generatedAt: Date

    public init(
        sequence: UInt64,
        mode: DisplayMode,
        taskBoard: TaskBoardSnapshot? = nil,
        tokenAudit: TokenAuditSnapshot? = nil,
        tokenMetrics: TokenMetricsSnapshot? = nil,
        waveform: AudioWaveformSnapshot? = nil,
        fault: DisplayFaultSnapshot? = nil,
        generatedAt: Date = Date()
    ) {
        self.sequence = sequence
        self.mode = mode
        self.taskBoard = taskBoard
        self.tokenAudit = tokenAudit
        self.tokenMetrics = tokenMetrics
        self.waveform = waveform
        self.fault = fault
        self.generatedAt = generatedAt
    }
}

/// Device facts obtained by the handshake: firmware version, board type and mode come from `sys.protocol.hello`, task capacity comes from the identity echo of the device business session,
/// and control message methods are the set enumerated by `sys.protocol.list`. Recovery completes only hello, and neither enumerates methods nor binds a device business session.
public struct ScreenDeviceInfo: Sendable, Equatable, Codable {
    public enum Mode: String, Sendable, Equatable, Codable {
        case application
        case recovery
    }

    public var deviceID: String
    public var firmwareVersion: String
    public var protocolVersion: Int
    public var screenWidth: Int
    public var screenHeight: Int
    public var transportKind: ScreenTransportKind
    public var board: String
    public var mode: Mode
    /// Number of tasks the device task pool can hold; 0 under Recovery.
    public var taskCapacity: Int
    /// Methods the device has registered as callable; empty under Recovery.
    public var controlMethods: Set<USBControlMethod>
    public var supportsInputReturn: Bool
    public var supportsConfigSyncV2: Bool
    public var supportsSemanticInteraction: Bool

    public init(
        deviceID: String = "SlashVibe-P4",
        firmwareVersion: String,
        board: String = "",
        mode: Mode = .application,
        taskCapacity: Int = 0,
        controlMethods: Set<USBControlMethod> = [],
        protocolVersion: Int = 1,
        screenWidth: Int = 0,
        screenHeight: Int = 0,
        transportKind: ScreenTransportKind = .cdc,
    supportsInputReturn: Bool = false,
    supportsConfigSyncV2: Bool = false,
    supportsSemanticInteraction: Bool = false,
    ) {
        self.deviceID = deviceID
        self.firmwareVersion = firmwareVersion
        self.protocolVersion = protocolVersion
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.transportKind = transportKind
        self.board = board
        self.mode = mode
        self.taskCapacity = taskCapacity
        self.controlMethods = controlMethods
        self.supportsInputReturn = supportsInputReturn
        self.supportsConfigSyncV2 = supportsConfigSyncV2
        self.supportsSemanticInteraction = supportsSemanticInteraction
    }
}

/// The page the device is currently on. The detail page carries the task it shows and the snapshot number the user saw at that time; for other pages both are zero.
/// The device reports only when a binding is established or when the page or detail task switches; focus, count and scroll position are not included.
public struct DisplayNavigationState: Sendable, Equatable, Codable {
    public enum Page: UInt8, Sendable, Equatable, Codable {
        case list = 0
        case detail = 1
        case token = 2
        case settings = 3
        case diagnostics = 4

        public var name: String {
            switch self {
            case .list: "list"
            case .detail: "detail"
            case .token: "token"
            case .settings: "settings"
            case .diagnostics: "diagnostics"
            }
        }
    }

    public let page: Page
    public let detailTaskID: UInt64
    public let viewedSnapshotNumber: UInt64

    public init(page: Page, detailTaskID: UInt64 = 0, viewedSnapshotNumber: UInt64 = 0) {
        self.page = page
        self.detailTaskID = detailTaskID
        self.viewedSnapshotNumber = viewedSnapshotNumber
    }
}

public struct ScreenConnectionState: Sendable, Equatable, Codable {
    public var phase: ScreenConnectionPhase
    public var deviceInfo: ScreenDeviceInfo?
    public var bindingGeneration: EndpointBindingGeneration?
    /// USB device node for the current macOS enumeration. It ties the physical CDC port to the audio interface on the same board.
    public var physicalUSBRegistryID: UInt64?
    public var reason: String?
    public var updatedAt: Date

    public init(
        phase: ScreenConnectionPhase,
        deviceInfo: ScreenDeviceInfo? = nil,
        bindingGeneration: EndpointBindingGeneration? = nil,
        physicalUSBRegistryID: UInt64? = nil,
        reason: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.phase = phase
        self.deviceInfo = deviceInfo
        self.bindingGeneration = bindingGeneration
        self.physicalUSBRegistryID = physicalUSBRegistryID
        self.reason = reason
        self.updatedAt = updatedAt
    }

    public static var disconnected: ScreenConnectionState {
        ScreenConnectionState(phase: .disconnected)
    }

    /// Loopback endpoint: the device lives inside the host process (simulated device), and has no controller, battery or firmware to read.
    public var isLoopback: Bool { deviceInfo?.transportKind == .loopback }
}

/// Embedded display connection snapshot consumed by UI such as the status bar.
public struct DisplayPresentationSnapshot: Sendable, Equatable {
    public var connectionState: ScreenConnectionState

    public init(connectionState: ScreenConnectionState = .disconnected) {
        self.connectionState = connectionState
    }

    public static let disconnected = DisplayPresentationSnapshot()
}

/// Board-side screen projection read model; `rebuildSnapshot` commits once.
public struct DisplayStateSnapshot: Sendable, Equatable {
    public var displayState: DisplayState
    public var lastSnapshot: DisplaySnapshot?

    public init(
        displayState: DisplayState = DisplayState(),
        lastSnapshot: DisplaySnapshot? = nil
    ) {
        self.displayState = displayState
        self.lastSnapshot = lastSnapshot
    }

    public static let empty = DisplayStateSnapshot()
}

public enum ScreenInboundEvent: Sendable, Equatable, Codable {
    /// The device's TX battery sample changed.
    case txBattery(USBTXBattery)
    case navigationState(DisplayNavigationState)
    /// One press or release of a controller key.
    case physicalInput(ScreenInputEvent)
    /// Joystick direction change; returning to center is also a change.
    case joystickDirection(ScreenJoystickChange)
    /// The device's requirement for host session scrolling.
    case hostScroll(HostScrollDirective)
    /// Input state is no longer continuous: the source became invalid, or the device gave a new baseline. Keys held before, directions deflected and scrolling in progress
    /// are all no longer valid; this is not the user letting go.
    case inputStateInvalidated
    /// The press edge of KEY4. KEY4 is consumed by the host (switching the display source), not forwarded to plugins, and does not enter the host key mapping;
    /// it is produced in both display modes.
    case sourceSwitchRequested(sampledMilliseconds: UInt32)
    case semanticInteraction(ScreenSemanticInteractionAction)
}

public enum ScreenSemanticInteractionActionKind: Sendable, Equatable, Codable {
    case submitWaitingOption
    case openHostSession
    case returnHostSession
    case previousQuestion
}

public struct ScreenSemanticInteractionAction: Sendable, Equatable, Codable {
    public let kind: ScreenSemanticInteractionActionKind
    public let optionKind: TaskCardInteractionOptionKind
    public let taskID: UInt64
    public let snapshotSequence: UInt64
    public let waitingID: UInt64
    public let optionID: UInt64
    /// The checked bitmap submitted by the device, with bit 0–5 corresponding to the delivery order of the current options; the simulated screen uses `optionID` when submitting.
    public let choices: UInt8?
    /// The dictation round carried when Other is selected on submit.
    public let dictationRound: UInt32?
    /// The operation number the device gave this user action, by which the host returns the operation result. Actions issued by the simulated screen have no operation number and use 0.
    public let operationNumber: UInt32

    public init(
        kind: ScreenSemanticInteractionActionKind,
        optionKind: TaskCardInteractionOptionKind = .normal,
        taskID: UInt64,
        snapshotSequence: UInt64,
        waitingID: UInt64 = 0,
        optionID: UInt64 = 0,
        choices: UInt8? = nil,
        dictationRound: UInt32? = nil,
        operationNumber: UInt32 = 0
    ) {
        precondition(taskID != 0)
        precondition(snapshotSequence != 0)
        precondition(kind == .submitWaitingOption || dictationRound == nil)
        switch kind {
        case .submitWaitingOption:
            precondition(waitingID != 0)
            // Choose either the device's bitmap or the simulated screen's stable ID.
            precondition((optionID != 0) != (choices != nil))
        case .previousQuestion:
            precondition(optionKind == .normal)
            precondition(waitingID != 0)
            precondition(optionID == 0 && choices == nil)
        case .openHostSession:
            // The question number is carried when opening the Mac input box for a specific question; it is 0 when opening an ordinary detail.
            precondition(optionKind == .normal)
            precondition(optionID == 0)
            precondition(choices == nil)
        case .returnHostSession:
            precondition(optionKind == .normal)
            precondition(waitingID == 0)
            precondition(optionID == 0)
            precondition(choices == nil)
        }
        self.kind = kind
        self.optionKind = optionKind
        self.taskID = taskID
        self.snapshotSequence = snapshotSequence
        self.waitingID = waitingID
        self.optionID = optionID
        self.choices = choices
        self.dictationRound = dictationRound
        self.operationNumber = operationNumber
    }
}

public struct ScreenInboundObservation: Sendable, Equatable, Codable {
    public let event: ScreenInboundEvent
    public let bindingGeneration: EndpointBindingGeneration

    public init(
        event: ScreenInboundEvent,
        bindingGeneration: EndpointBindingGeneration
    ) {
        self.event = event
        self.bindingGeneration = bindingGeneration
    }
}

public struct ScreenPacketFrame: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public var kind: ScreenPacketKind
    public var sequence: UInt64
    public var chunkIndex: Int
    public var chunkCount: Int
    public var payload: Data
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: ScreenPacketKind,
        sequence: UInt64,
        chunkIndex: Int = 0,
        chunkCount: Int = 1,
        payload: Data,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.sequence = sequence
        self.chunkIndex = chunkIndex
        self.chunkCount = chunkCount
        self.payload = payload
        self.createdAt = createdAt
    }
}
