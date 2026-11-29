import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import UniformTypeIdentifiers

/// File reading adapter for bulk import.
/// Under the sandbox, URLs obtained from fileImporter / drag and drop need a security scope to be read.
public struct UserDictionaryImportFileReader {
    public enum FormatError: Error, Sendable, Equatable {
        case unsupportedFileType
        case invalidCSV
    }

    public init() {}

    /// Supported import file types: plain text and CSV.
    public static let supportedContentTypes: [UTType] = [.plainText, .commaSeparatedText]

    public func readText(at url: URL) throws -> String {
        let fileExtension = url.pathExtension.lowercased()
        guard ["txt", "csv"].contains(fileExtension) else {
            throw FormatError.unsupportedFileType
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            // Strict UTF-8: binary/corrupt files fail here instead of being decoded into garbled words
            guard let text = String(data: data, encoding: .utf8) else {
                throw UserDictionaryImportFileError.unreadable
            }
            let content = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            return fileExtension == "csv" ? try decodeCSV(content) : content
        } catch let error as FormatError {
            throw error
        } catch {
            throw UserDictionaryImportFileError.unreadable
        }
    }

    private func decodeCSV(_ text: String) throws -> String {
        try text.components(separatedBy: .newlines).map { line in
            guard !line.isEmpty else { return "" }
            guard line.first == "\"" else {
                guard !line.contains(","), !line.contains("\"") else {
                    throw FormatError.invalidCSV
                }
                return line
            }
            var index = line.index(after: line.startIndex)
            var word = ""
            while index < line.endIndex {
                let character = line[index]
                index = line.index(after: index)
                if character == "\"" {
                    if index < line.endIndex, line[index] == "\"" {
                        word.append("\"")
                        index = line.index(after: index)
                    } else {
                        guard index == line.endIndex else { throw FormatError.invalidCSV }
                        return word
                    }
                } else {
                    word.append(character)
                }
            }
            throw FormatError.invalidCSV
        }.joined(separator: "\n")
    }
}
