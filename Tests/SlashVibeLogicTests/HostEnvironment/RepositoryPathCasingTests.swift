import Foundation
import Testing

/// Repository hygiene check protecting against the macOS case-insensitive filesystem.
///
/// Checks path reference casing only inside markdown under `docs/`, avoiding reading every file in the whole repo from disk
/// and slowing down the full test run.
@Suite("RepositoryPathCasing")
struct RepositoryPathCasingTests {
    @Test
    func trackedPathsDoNotCollideIgnoringCase() throws {
        let paths = try trackedRepositoryPaths()
        let grouped = Dictionary(grouping: paths, by: { $0.lowercased() })
        let collisions = grouped
            .values
            .filter { Set($0).count > 1 }
            .map { $0.sorted() }

        #expect(collisions.isEmpty, "Found case-colliding tracked paths: \(collisions)")
    }

    /// Doc links should point to the lowercase `docs/` directory; macOS case-insensitivity lets
    /// `Docs/` links pass locally but break on Linux / CI.
    @Test
    func docsMarkdownDoNotReferenceUppercaseDocsPrefix() throws {
        let forbiddenDocsPrefix = "Doc" + "s/"
        let offenders = try trackedDocsMarkdownPaths()
            .filter { path in
                let url = repositoryRootURL.appending(path: path)
                guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
                    return false
                }
                return contents.contains(forbiddenDocsPrefix)
            }

        #expect(offenders.isEmpty, "Found docs that reference '\(forbiddenDocsPrefix)': \(offenders)")
    }
}

private let repositoryRootURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // Support/
    .deletingLastPathComponent() // SlashVibeTests/
    .deletingLastPathComponent() // Tests/
    .deletingLastPathComponent() // repo root

private func trackedRepositoryPaths() throws -> [String] {
    try runGitLSFiles(arguments: [])
}

private func trackedDocsMarkdownPaths() throws -> [String] {
    try runGitLSFiles(arguments: ["docs/**/*.md"])
}

private func runGitLSFiles(arguments: [String]) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "ls-files"] + arguments
    process.currentDirectoryURL = repositoryRootURL

    let outputPipe = Pipe()
    process.standardOutput = outputPipe

    try process.run()
    // Drain the pipe while git writes. Calling waitUntilExit() before reading
    // deadlocks once the output exceeds the OS pipe buffer (full `git ls-files`
    // on this repo is ~84KB): git blocks on write, the parent blocks on wait.
    let outputData = try outputPipe.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()

    let output = String(decoding: outputData, as: UTF8.self)

    return output
        .split(separator: "\n")
        .map(String.init)
}
