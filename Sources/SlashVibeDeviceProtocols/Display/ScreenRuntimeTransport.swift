import Foundation

public protocol ScreenRuntimeTransport:
    ScreenRuntimeEventSource,
    ScreenCommandPort,
    ScreenUserActionResultPort,
    ScreenOtherDictationResultPort {}
