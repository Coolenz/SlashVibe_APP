import Foundation

/// Scene context uploaded with `session.start` / `context.polish` (the on-the-wire `sceneContext` field).
/// Uploaded only when polish is requested; the server routes templates by scene.
///
/// `screenLines` is the only on-the-wire screen field —
/// the OCR lines of one frozen-window screenshot (index is the line number), uploaded in AI scenes via start or `context.polish`;
/// term / source mapping is derived by server-side extraction, and the client does not generate it. The protocol has no textbox
/// or `axContentText` field (local AX concatenation details do not enter the upload payload).
///
/// Pure capture data (scene/appName are decided at handshake, and screenLines can be sent late); session-level config such as style level
/// is not here — `styleLevel` is in `PolishRequest` (at the same level as provider/model,
/// frozen by the server at handshake, which a whole-snapshot `context.polish` replacement of sceneContext cannot touch).
public struct SceneContextPayload: Sendable, Equatable {
    public let scene: Scene
    public let appName: String?
    /// OCR screen lines of the frozen window; nil for non-AI scenes, or when capture is unavailable / not finished before key-up.
    public let screenLines: [String]?

    public init(
        scene: Scene,
        appName: String? = nil,
        screenLines: [String]? = nil
    ) {
        self.scene = scene
        self.appName = appName
        self.screenLines = screenLines
    }
}
