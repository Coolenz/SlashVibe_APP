import Foundation

/// Island eyebrow-row working directory: shows only the last directory segment (a home directory shows its directory name).
enum IslandPathFormatting {
    static func directoryName(_ path: String) -> String {
        let trimmed = (path as NSString).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let last = (trimmed as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }
}
