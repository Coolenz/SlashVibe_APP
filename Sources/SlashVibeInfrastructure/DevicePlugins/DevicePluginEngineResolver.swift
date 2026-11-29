import Foundation
import SlashVibeDomain

/// Engine resolution adapter (BYOR). Candidate order: harvested login shell PATH → common install directories
/// (the PATH inherited by a GUI app does not include the Homebrew location, and harvesting with `$SHELL -l` is the
/// standard way to align with the terminal environment, the same as VS Code); version probing runs `<engine> --version`, with a timeout and terminate.
/// The login PATH is harvested once per host run and cached (including the failure fallback -- a bad rc file should not make every
/// launch wait out the full timeout).
public actor DevicePluginEngineResolver: DevicePluginEngineResolverPort {
    /// Hard timeout for harvesting and probing: hang scenarios such as a bad rc file or the Rosetta first-launch dialog are closed out by it.
    private static let subprocessTimeoutSeconds: TimeInterval = 3
    /// Common install directories added besides PATH (Apple Silicon and Intel Homebrew prefixes).
    private static let defaultFallbackDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    private let fileManager: FileManager
    private let fallbackDirectories: [String]
    /// Fixed search paths (injected by tests): once set, no login shell harvesting is done.
    private let searchPathOverride: String?
    private var cachedSearchPath: String?

    public init(
        fileManager: FileManager = .default,
        searchPathOverride: String? = nil,
        fallbackDirectories: [String]? = nil
    ) {
        self.fileManager = fileManager
        self.searchPathOverride = searchPathOverride
        self.fallbackDirectories = fallbackDirectories ?? Self.defaultFallbackDirectories
    }

    public func resolve(_ requirement: DevicePluginEngineRequirement) async -> DevicePluginEngineResolution {
        let executableNames: [String]
        switch requirement.kind {
        case .node:
            executableNames = ["node"]
        case .python:
            // python3 is the canonical name on macOS and Homebrew; python is the fallback (user-installed environments).
            executableNames = ["python3", "python"]
        }
        var bestFoundVersion: String?
        for directory in await searchDirectories() {
            for name in executableNames {
                let candidate = directory.appendingPathComponent(name, isDirectory: false)
                guard isExecutableFile(candidate) else { continue }
                guard let minimumVersion = requirement.minimumVersion else {
                    return .resolved(executablePath: candidate.path)
                }
                guard let output = await Self.probeVersion(
                    executablePath: candidate.path,
                    timeout: Self.subprocessTimeoutSeconds) else { continue }
                if requirement.isSatisfied(byInstalledVersion: output) {
                    return .resolved(executablePath: candidate.path)
                }
                if bestFoundVersion == nil {
                    bestFoundVersion = Self.leadingVersionText(in: output) ?? output
                }
            }
        }
        if let foundVersion = bestFoundVersion {
            return .failed(.versionUnmet(requirement: requirement, foundVersion: foundVersion))
        }
        return .failed(.notFound(requirement: requirement))
    }

    public func pathEnvironment() async -> String {
        if let searchPathOverride {
            return searchPathOverride
        }
        if let cachedSearchPath {
            return cachedSearchPath
        }
        let harvested = await Self.harvestLoginPath(timeout: Self.subprocessTimeoutSeconds)
        let fallback = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let resolved = harvested ?? fallback
        cachedSearchPath = resolved
        return resolved
    }

    private func searchDirectories() async -> [URL] {
        var seen = Set<String>()
        var directories: [URL] = []
        for component in await pathEnvironment().split(separator: ":") {
            let url = URL(fileURLWithPath: String(component), isDirectory: true)
            if seen.insert(url.standardizedFileURL.path).inserted {
                directories.append(url)
            }
        }
        for path in fallbackDirectories where !seen.contains(path) {
            directories.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        return directories
    }

    private func isExecutableFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: url.path)
    }

    // MARK: - Subprocess probing

    /// Login shell PATH harvesting: extracted between sentinels to rule out pollution from rc file output. On failure/timeout
    /// returns nil, and the caller falls back to the host PATH.
    private static func harvestLoginPath(timeout: TimeInterval) async -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let marker = "__SVPATH__"
        let command = "printf '\(marker)%s\(marker)' \"$PATH\""
        guard let output = await runSubprocess(
            executablePath: shell, arguments: ["-l", "-c", command], timeout: timeout) else { return nil }
        guard let start = output.range(of: marker), let end = output.range(of: marker, range: start.upperBound..<output.endIndex) else {
            return nil
        }
        let path = String(output[start.upperBound..<end.lowerBound])
        return path.isEmpty ? nil : path
    }

    /// The raw stdout of `<engine> --version` (after trim); failure and timeout both give nil.
    private static func probeVersion(executablePath: String, timeout: TimeInterval) async -> String? {
        await runSubprocess(
            executablePath: executablePath, arguments: ["--version"], timeout: timeout)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func leadingVersionText(in probeOutput: String) -> String? {
        guard let match = probeOutput.firstMatch(of: /\d+(?:\.\d+)*/) else { return nil }
        return String(match.output)
    }

    /// Generic probing subprocess: whichever comes first, exit takes stdout (first 64 KB; probe output is far smaller), and a timeout
    /// terminates the process through the cancellation handle -- the group waits for all child tasks before returning, so the waiting side must
    /// be interruptible, otherwise the timeout is meaningless. The Process object is created and touched only inside the child task and does not cross isolation.
    private static func runSubprocess(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval
    ) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = Pipe()
                do {
                    try process.run()
                } catch {
                    return nil
                }
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                        process.terminationHandler = { terminated in
                            guard terminated.terminationStatus == 0 else {
                                continuation.resume(returning: nil)
                                return
                            }
                            let data = pipe.fileHandleForReading.readData(ofLength: 64 * 1024)
                            continuation.resume(returning: String(data: data, encoding: .utf8))
                        }
                    }
                } onCancel: {
                    if process.isRunning {
                        process.terminate()
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
