/// A source observation related to an agent turn.
///
/// The outer AgentObservation provides the SessionID, time and evidence category; the Payload also provides
/// the turnKey already normalized by Infrastructure, from which Application constructs the TurnID.
public enum TurnObservation: Sendable, Equatable, Codable {
    case started(TurnStartObservation)
    case progress(TurnProgressObservation)
    case completed(TurnCompletionObservation)
    case failed(TurnCompletionObservation)
    case aborted(TurnCompletionObservation)
    case todoList(TodoListObservation)
}
