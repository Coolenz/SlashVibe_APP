import Foundation

/// Scene classifier: foreground app identity → scene.
/// Total function: a miss returns `.other`, with no failure path (capture-side failures are translated to empty fields at the Infrastructure boundary).
/// `classify` is async: the rule source changes from compile-time static data to `SceneRulesSource` (remote + bundled fallback),
/// so fetching rules needs await, but the provider's total-function contract guarantees a value is always returned.
public protocol SceneClassifier: Sendable {
    func classify(identity: AppIdentity) async -> SceneClassification
}
