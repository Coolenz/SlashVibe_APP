import Foundation
import SlashVibeDeviceProtocols

struct AXBrowserURLNode {
    let role: String
    var document: String? = nil
    var subrole: String? = nil
    var description: String? = nil
    var value: String? = nil
}

enum AXBrowserURLReader {
    static func find<Node>(
        in root: Node,
        nodeBudget: Int,
        withinBudget: () -> Bool,
        readNode: (Node) -> AXBrowserURLNode,
        readChildren: (Node) -> [Node]
    ) -> String? {
        var queue = [root]
        var index = 0
        while index < queue.count, index < nodeBudget, withinBudget() {
            let element = queue[index]
            index += 1
            let node = readNode(element)
            if let document = normalizedURL(node.document) { return document }
            if node.role == "AXTextField" {
                let hint = ((node.subrole ?? "") + " " + (node.description ?? "")).lowercased()
                if hint.contains("url") || hint.contains("address") || hint.contains("\u{5730}\u{5740}"), // Chinese word for "address", matched against localized AX hints
                   let address = normalizedURL(node.value) {
                    return address
                }
            }
            // Input fields and links in a web page are not the browser address bar; also keep body text from consuming the address-read budget.
            if node.role != "AXWebArea" {
                queue.append(contentsOf: readChildren(element))
            }
        }
        return nil
    }

    private static func normalizedURL(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.contains(where: \.isWhitespace) else { return nil }
        let candidate = value.contains("://") ? value : "https://" + value
        guard let url = URL(string: candidate),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return candidate
    }
}
