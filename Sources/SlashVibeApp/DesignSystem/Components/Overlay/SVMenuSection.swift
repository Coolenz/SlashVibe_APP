import AppKit
import SwiftUI

struct SVMenuSection: Identifiable {
    let id = UUID()
    var title: String? = nil
    let items: [SVMenuItem]
}
