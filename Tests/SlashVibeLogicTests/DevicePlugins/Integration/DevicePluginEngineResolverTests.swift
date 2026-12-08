import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Behavior surface of the engine resolver (BYOR): PATH-ordered candidates, `--version` probing and version comparison,
/// no probing when no version is declared. Candidate paths are fixed by injection (harvesting the real login PATH is host environment behavior,
/// not pinned in unit tests).
@Suite
struct DevicePluginEngineResolverTests {
    /// Creates a temporary bin directory and puts a fake engine script in it.
    private func makeBinDirectory(scripts: [String: String]) throws -> URL {
        let bin = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-engine-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (name, body) in scripts {
            let url = bin.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return bin
    }

    private func makeResolver(searchPath: String) -> DevicePluginEngineResolver {
        DevicePluginEngineResolver(searchPathOverride: searchPath, fallbackDirectories: [])
    }

    @Test
    func resolvesFirstExecutableOnPathWithoutProbingWhenNoVersionDeclared() async throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-engine-probe-marker-\(UUID().uuidString)")
        let bin = try makeBinDirectory(scripts: [
            "node": #"if [ "$1" = "--version" ]; then touch "\#(marker.path)"; fi; echo v22.11.0"#,
        ])
        defer { try? FileManager.default.removeItem(at: bin) }
        let resolver = makeResolver(searchPath: bin.path)

        let requirement = DevicePluginEngineRequirement(kind: .node, minimumVersion: nil)
        let resolution = await resolver.resolve(requirement)

        #expect(resolution == .resolved(executablePath: bin.appendingPathComponent("node").path))
        // No version declared means no probing: a needless subprocess spawn is pure overhead.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func versionProbeSatisfiesAndRejects() async throws {
        let oldBin = try makeBinDirectory(scripts: ["node": "echo v18.20.4"])
        let newBin = try makeBinDirectory(scripts: ["node": "echo v22.11.0"])
        defer {
            try? FileManager.default.removeItem(at: oldBin)
            try? FileManager.default.removeItem(at: newBin)
        }
        let requirement = DevicePluginEngineRequirement(kind: .node, minimumVersion: "22")

        // There is only this one candidate and its version is too low: versionUnmet carries the measured version.
        let onlyOld = makeResolver(searchPath: oldBin.path)
        let low = await onlyOld.resolve(requirement)
        #expect(low == .failed(.versionUnmet(requirement: requirement, foundVersion: "18.20.4")))

        // When the first candidate does not satisfy, keep looking further: with old and new coexisting, the new usable version is used.
        let both = makeResolver(searchPath: "\(oldBin.path):\(newBin.path)")
        let recovered = await both.resolve(requirement)
        #expect(recovered == .resolved(executablePath: newBin.appendingPathComponent("node").path))

        // The new version comes first and is hit directly.
        let reversed = makeResolver(searchPath: "\(newBin.path):\(oldBin.path)")
        let high = await reversed.resolve(requirement)
        #expect(high == .resolved(executablePath: newBin.appendingPathComponent("node").path))
    }

    @Test
    func pythonProbesPython3FirstAndParsesPrefixedOutput() async throws {
        let bin = try makeBinDirectory(scripts: ["python3": "echo 'Python 3.12.1 (main)'"])
        defer { try? FileManager.default.removeItem(at: bin) }
        let resolver = makeResolver(searchPath: bin.path)

        let resolution = await resolver.resolve(
            DevicePluginEngineRequirement(kind: .python, minimumVersion: "3.12"))

        #expect(resolution == .resolved(executablePath: bin.appendingPathComponent("python3").path))
    }

    @Test
    func missingEngineReportsNotFound() async throws {
        let bin = try makeBinDirectory(scripts: [:])
        defer { try? FileManager.default.removeItem(at: bin) }
        let resolver = makeResolver(searchPath: bin.path)

        let resolution = await resolver.resolve(
            DevicePluginEngineRequirement(kind: .node, minimumVersion: "22"))

        #expect(resolution == .failed(.notFound(requirement: .init(kind: .node, minimumVersion: "22"))))
    }

    @Test
    func hangingProbeTimesOutAndFallsThrough() async throws {
        // Probe hangs (sleep never exits): after the timeout skip that candidate and look for the next.
        let hungBin = try makeBinDirectory(scripts: ["node": "sleep 30"])
        let liveBin = try makeBinDirectory(scripts: ["node": "echo v22.0.0"])
        defer {
            try? FileManager.default.removeItem(at: hungBin)
            try? FileManager.default.removeItem(at: liveBin)
        }
        let resolver = DevicePluginEngineResolver(
            searchPathOverride: "\(hungBin.path):\(liveBin.path)",
            fallbackDirectories: [])

        let resolution = await resolver.resolve(
            DevicePluginEngineRequirement(kind: .node, minimumVersion: "22"))

        #expect(resolution == .resolved(executablePath: liveBin.appendingPathComponent("node").path))
    }
}
