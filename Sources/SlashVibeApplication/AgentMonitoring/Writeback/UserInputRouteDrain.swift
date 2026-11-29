import SlashVibeDomain

/// Port Application uses when cleaning up UserInput response channels that no longer have business waiting value.
///
/// Infrastructure resolves the canonical UserInputID into the real route. Cleaning up repeatedly or when the route
/// no longer exists both count as success; implementations must still record diagnostics that occur when sending the final frame or releasing resources.
public protocol UserInputRouteDrain: Sendable {
    func drain(requestIDs: Set<UserInputID>) async
}
