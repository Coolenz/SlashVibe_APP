import AppKit
import Foundation
import SlashVibeDomain

/// The Screen's input ownership can only be handed over after the target session has finished navigating.
public struct DeviceHostSessionJumpAdapter: JumpAnchorExecutionPort {
    private let otherHosts: any JumpAnchorExecutionPort
    private let claudeGuiSessionID: @Sendable (String) async -> String?
    private let focusClaudeSession: @Sendable (String) async -> Bool

    public init(
        otherHosts: any JumpAnchorExecutionPort,
        claudeGuiSessionID: @escaping @Sendable (String) async -> String?
    ) {
        self.init(otherHosts: otherHosts, claudeGuiSessionID: claudeGuiSessionID,
                  focusClaudeSession: { await ClaudeDesktopSessionFocus.waitUntilReady(guiSessionID: $0) })
    }

    init(
        otherHosts: any JumpAnchorExecutionPort,
        claudeGuiSessionID: @escaping @Sendable (String) async -> String?,
        focusClaudeSession: @escaping @Sendable (String) async -> Bool
    ) {
        self.otherHosts = otherHosts
        self.claudeGuiSessionID = claudeGuiSessionID
        self.focusClaudeSession = focusClaudeSession
    }

    public func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {
        if case .application(.claudeDesktopSession(let sessionID)) = anchor {
            guard let guiSessionID = await claudeGuiSessionID(sessionID), !guiSessionID.isEmpty else {
                throw .targetNotFound
            }
            try await otherHosts.open(anchor)
            guard await focusClaudeSession(guiSessionID) else { throw .executionFailed }
            return
        }
        guard case .application(.codexThread(let threadID)) = anchor else {
            try await otherHosts.open(anchor)
            return
        }
        guard let url = URL(string: "codex://threads/\(threadID)"),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { throw .hostUnavailable }
        do {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: .init())
        } catch {
            throw .executionFailed
        }
    }
}
