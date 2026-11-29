import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain

/// Empty port assembly for AgentMonitorCoordinator: the four input/output ports are all wired to no-ops,
/// tests drive only the ingest / snapshot streams. Production assembly is in SlashVibeApp/Composition;
/// when the port protocol shape evolves this type is the sole wiring point on the test side.
final class NullAgentMonitorPorts:
    UserInputRouteDrain,
    UserInputWritebackPort,
    CompletionNotifier,
    JumpAnchorExecutionPort,
    @unchecked Sendable
{
    func drain(requestIDs: Set<UserInputID>) async {}
    func submit(_ submission: ApprovalSubmission) async throws(UserInputWritebackError) {}
    func submit(_ submission: QuestionSubmission) async throws(UserInputWritebackError) -> [QuestionAnswersObservation.Answer] { [] }
    func submit(_ submission: PlanApprovalSubmission) async throws(UserInputWritebackError) {}
    func submit(_ dismissal: UserActionDismissal) async throws(UserInputWritebackError) {}
    func upsert(presence: AgentPresence) async {}
    func remove(turnID: TurnID) async {}
    func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {}
}

func makeAgentMonitorCoordinatorForTest() -> AgentMonitorCoordinator {
    let ports = NullAgentMonitorPorts()
    return AgentMonitorCoordinator(
        drainPort: ports,
        completionPort: ports,
        writebackPort: ports,
        jumpPort: ports
    )
}
