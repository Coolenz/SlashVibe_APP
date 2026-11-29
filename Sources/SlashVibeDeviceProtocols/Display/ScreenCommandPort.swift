import Foundation

public protocol ScreenCommandPort: Sendable {
    func sendInputCommand(_ input: ScreenInputEventKind) async throws
}
