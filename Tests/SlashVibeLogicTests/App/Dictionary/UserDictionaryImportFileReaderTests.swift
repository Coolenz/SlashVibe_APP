import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

@Suite("UserDictionaryImportFileReader")
struct UserDictionaryImportFileReaderTests {
    @Test
    func rejectsUnsupportedExtensionEvenForUTF8Text() throws {
        try withFile(extension: "conf", contents: Data("SlashVibe".utf8)) { url in
            #expect(throws: UserDictionaryImportFileReader.FormatError.unsupportedFileType) {
                try UserDictionaryImportFileReader().readText(at: url)
            }
        }
    }

    @Test
    func decodesSingleColumnCSVQuotesAndCRLF() throws {
        try withFile(extension: "csv", contents: Data("\"hello, world\"\r\n\"say \"\"hello\"\"\"\r\nCodex".utf8)) { url in
            let text = try UserDictionaryImportFileReader().readText(at: url)
            let plan = UserDictionaryImport.makePlan(fileName: "words.csv", text: text, existingWords: [], remainingCapacity: 200)
            #expect(plan.addedWords == ["hello, world", "say \"hello\"", "Codex"])
        }
    }

    @Test
    func rejectsInvalidUTF8() throws {
        try withFile(extension: "txt", contents: Data([0xFF, 0xFE])) { url in
            #expect(throws: UserDictionaryImportFileError.unreadable) {
                try UserDictionaryImportFileReader().readText(at: url)
            }
        }
    }

    private func withFile(extension fileExtension: String, contents: Data, body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(fileExtension)
        try contents.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }
}
