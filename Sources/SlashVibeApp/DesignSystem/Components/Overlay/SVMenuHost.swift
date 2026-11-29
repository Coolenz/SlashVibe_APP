import AppKit
import SwiftUI

@MainActor
final class SVMenuHost: ObservableObject {
    enum Edge { case leading, trailing }

    struct Request: Identifiable {
        let id = UUID()
        /// Position of the trigger control in `nightCanvas` coordinates; for a context menu it is the mouse point (width and height 0).
        let anchor: CGRect
        let width: CGFloat
        let edge: Edge
        let label: String
        let content: AnyView
    }

    @Published private(set) var request: Request?

    func present(_ request: Request) { self.request = request }

    func dismiss() { request = nil }

    func present(sections: [SVMenuSection], anchor: CGRect, width: CGFloat, edge: Edge, label: String) {
        var dismissRef: (() -> Void)?
        let panel = SVMenuPanel(sections: sections) { dismissRef?() }
        let request = Request(anchor: anchor, width: width, edge: edge, label: label, content: AnyView(panel))
        dismissRef = { [weak self] in
            guard self?.request?.id == request.id else { return }
            self?.dismiss()
        }
        present(request)
    }
}


private struct SVMenuHostKey: EnvironmentKey {
    static let defaultValue: SVMenuHost? = nil
}


extension EnvironmentValues {
    /// Injected by `AppCanvas`; nil outside the canvas (test host, standalone floating panels).
    var svMenuHost: SVMenuHost? {
        get { self[SVMenuHostKey.self] }
        set { self[SVMenuHostKey.self] = newValue }
    }
}
