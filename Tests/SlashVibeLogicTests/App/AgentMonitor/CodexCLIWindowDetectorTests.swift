import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `CodexCLIWindowDetector`: lsof parsing + TTY filtering (CLI window vs app-server resource cache).
@Suite struct CodexCLIWindowDetectorTests {

    /// The fixture uses the same user directory as the production default; avoid hardcoding another developer's home
    /// path, which would make the parser reject all rollout paths on different machines.
    private let sessionRoot = AgentMonitorPaths.codexSessionsDirectoryURL().path

    // MARK: - parseHeldRollouts

    @Test
    func parsesPidFDNameStreamKeepsRolloutsAndTTY() {
        // A subset of real `lsof -F pfn`: two process sections, each with a rollout + non-rollout file open.
        let output = """
        p1073
        fcwd
        n/
        f23u
        n\(sessionRoot)/2026/07/19/rollout-019f7967.jsonl
        f24u
        n/Users/user/.codex/logs_2.sqlite
        p81127
        f32u
        n\(sessionRoot)/2026/07/31/rollout-019fb85b.jsonl
        """
        let held = CodexCLIWindowDetector.parseHeldRollouts(from: output)
        #expect(held[1073]?.rollouts.map { $0.lastPathComponent } == ["rollout-019f7967.jsonl"])
        #expect(held[81127]?.rollouts.map { $0.lastPathComponent } == ["rollout-019fb85b.jsonl"])

        // The terminal TTY and the rollout are captured in the same process segment.
        let outputWithTTY = """
        p24350
        f0
        n/dev/ttys000
        f1
        n/dev/ttys000
        f38
        n\(sessionRoot)/2026/08/03/rollout-019fc641.jsonl
        """
        let heldWithTTY = CodexCLIWindowDetector.parseHeldRollouts(from: outputWithTTY)
        #expect(heldWithTTY[24350]?.rollouts.map { $0.lastPathComponent } == ["rollout-019fc641.jsonl"])
        #expect(heldWithTTY[24350]?.tty == "/dev/ttys000")
    }

    @Test
    func ignoresFilesOutsideSessionRoot() {
        let output = """
        p42
        f1u
        n\(sessionRoot)/2026/07/19/rollout-keep.jsonl
        f2u
        n/Users/user/.codex/archived_sessions/rollout-archived.jsonl
        f3u
        n\(sessionRoot)/2026/07/19/session-notes.jsonl
        """
        let held = CodexCLIWindowDetector.parseHeldRollouts(from: output)
        #expect(held[42]?.rollouts.map { $0.lastPathComponent } == ["rollout-keep.jsonl"])
    }

    // MARK: - host parsing

    @Test
    func hostRecognizesKnownTerminalAppPaths() {
        #expect(CodexCLIWindowDetector.host(from: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal") == .appleTerminal)
        #expect(CodexCLIWindowDetector.host(from: "/Applications/iTerm.app/Contents/MacOS/iTerm2") == .iTerm)
        #expect(CodexCLIWindowDetector.host(from: "/Applications/Ghostty.app/Contents/MacOS/ghostty") == .ghostty)
        #expect(CodexCLIWindowDetector.host(from: "/Applications/Warp.app/Contents/MacOS/Warp") == .warp)
        #expect(CodexCLIWindowDetector.host(from: "/Applications/WezTerm.app/Contents/MacOS/wezterm") == .wezTerm)
        // A non-terminal process is not the host.
        #expect(CodexCLIWindowDetector.host(from: "/Applications/ChatGPT.app/Contents/Resources/codex") == nil)
        #expect(CodexCLIWindowDetector.host(from: "-zsh") == nil)
    }

    @Test
    func resolveHostWalksUpToTerminalApp() {
        let detector = CodexCLIWindowDetector(runShell: { executable, args in
            if executable.lastPathComponent == "ps", args.contains("command=") {
                switch args[1] {
                case "24350": return "/Applications/ChatGPT.app/Contents/Resources/codex\n"
                case "923": return "-zsh\n"
                case "919": return "login -pf user\n"
                case "657": return "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal\n"
                default: return nil
                }
            }
            if executable.lastPathComponent == "ps", args.contains("ppid=") {
                switch args[1] {
                case "24350": return "923\n"
                case "923": return "919\n"
                case "919": return "657\n"
                case "657": return "1\n"
                default: return nil
                }
            }
            return nil
        })
        #expect(detector.resolveHost(for: 24350) == .appleTerminal)
    }

    // MARK: - reconstructJumpAnchor

    @Test
    func reconstructJumpAnchorMapsHostAndTTY() {
        #expect(CodexCLIWindowDetector.reconstructJumpAnchor(host: .appleTerminal, tty: "/dev/ttys000")
            == .terminal(.appleTerminalTab(tty: "/dev/ttys000")))
        #expect(CodexCLIWindowDetector.reconstructJumpAnchor(host: .iTerm, tty: "/dev/ttys001")
            == .terminal(.iTermSessionByTty(tty: "/dev/ttys001")))
        #expect(CodexCLIWindowDetector.reconstructJumpAnchor(host: .ghostty, tty: "/dev/ttys002")
            == .terminal(.application(.ghostty)))
        #expect(CodexCLIWindowDetector.reconstructJumpAnchor(host: .appleTerminal, tty: nil)
            == .terminal(.application(.appleTerminal)))
        #expect(CodexCLIWindowDetector.reconstructJumpAnchor(host: nil, tty: "/dev/ttys000") == nil)
    }

    // MARK: - detect (TTY filtering)

    @Test
    func detectKeepsOnlyTtyHeldProcessesAndCarriesTheirTTY() {
        let lsofOutput = """
        p1073
        f31u
        n\(sessionRoot)/rollout-app-server.jsonl
        p81127
        f32u
        n\(sessionRoot)/rollout-cli-1.jsonl
        p98128
        f33u
        n\(sessionRoot)/rollout-cli-2.jsonl
        """
        // ps: 1073 has no TTY (??), 81127/98128 are attached to s000/s007.
        let detector = CodexCLIWindowDetector(
            runShell: { executable, args in
                if executable.lastPathComponent == "lsof" {
                    return lsofOutput
                }
                if executable.lastPathComponent == "ps", args.first == "-p" {
                    let pid = args[1]
                    switch pid {
                    case "1073": return "??\n"
                    case "81127": return "s000\n"
                    case "98128": return "s007\n"
                    default: return nil
                    }
                }
                return nil
            }
        )

        let windows = detector.detect()
        let paths = Set(windows.map { $0.rolloutURL.lastPathComponent })
        #expect(paths == ["rollout-cli-1.jsonl", "rollout-cli-2.jsonl"])
        #expect(!paths.contains("rollout-app-server.jsonl"))

        // The captured TTY is carried out with the window record.
        let ttyLsof = """
        p81127
        f0
        n/dev/ttys000
        f32u
        n\(sessionRoot)/rollout-cli-1.jsonl
        """
        let ttyDetector = CodexCLIWindowDetector(runShell: { executable, args in
            if executable.lastPathComponent == "lsof" { return ttyLsof }
            if executable.lastPathComponent == "ps", args.first == "-p" { return "ttys000\n" }
            return nil
        })
        #expect(ttyDetector.detect().map { $0.tty } == ["/dev/ttys000"])
    }

    @Test
    func detectReturnsEmptyWhenLsofFails() {
        let detector = CodexCLIWindowDetector(runShell: { _, _ in nil })
        #expect(detector.detect().isEmpty)
    }

    @Test
    func detectTreatsDashAndEmptyTTYAsNotWindow() {
        let lsofOutput = """
        p1
        f1u
        n\(sessionRoot)/rollout-a.jsonl
        p2
        f2u
        n\(sessionRoot)/rollout-b.jsonl
        p3
        f3u
        n\(sessionRoot)/rollout-c.jsonl
        """
        let detector = CodexCLIWindowDetector(runShell: { executable, args in
            if executable.lastPathComponent == "lsof" { return lsofOutput }
            if executable.lastPathComponent == "ps", args.first == "-p" {
                switch args[1] {
                case "1": return "-\n"
                case "2": return "\n"
                case "3": return "ttys001\n"
                default: return nil
                }
            }
            return nil
        })
        let windows = detector.detect()
        #expect(windows.map { $0.rolloutURL.lastPathComponent } == ["rollout-c.jsonl"])
    }
}
