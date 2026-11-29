import Darwin
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Process ancestry collection (macOS OS adapter): walks the chain with pure syscalls (`proc_pidinfo` for
/// ppid + start time, `proc_pidpath` for the executable path, `kern.procargs2` for the full
/// command line), without spawning subprocesses.
///
/// Data source for calibrating the ancestry of the hook-sending process (design/reduction.md "Chain and Observation · sender process
/// ancestry"): depth is bounded (`ProcessAncestry.maximumDepth`); on reaching launchd, hitting a cycle,
/// or a process exiting / becoming unreadable midway → stop at the chain collected so far (a partial chain is still valid evidence); if the starting point
/// itself is unreadable → nil.
public struct ProcessAncestryWalker: Sendable {

    public init() {}

    /// Walk the chain upward from `pid` (inclusive); the chain head = the sending process itself, followed by each parent level.
    public func walk(from pid: Int32) -> ProcessAncestry? {
        var chain: [AncestorProcess] = []
        var visited: Set<Int32> = []
        var current = pid
        while chain.count < ProcessAncestry.maximumDepth, current > 1, !visited.contains(current) {
            visited.insert(current)
            guard let ancestor = Self.readAncestor(pid: current) else { break }
            chain.append(ancestor.ancestor)
            current = ancestor.ppid
        }
        guard !chain.isEmpty else { return nil }
        return ProcessAncestry(chain: chain)
    }

    private static func readAncestor(pid: Int32) -> (ancestor: AncestorProcess, ppid: Int32)? {
        var info = proc_bsdinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize else {
            return nil
        }
        let launchTime = Date(
            timeIntervalSince1970: Double(info.pbi_start_tvsec)
                + Double(info.pbi_start_tvusec) / 1_000_000
        )
        guard let executable = executableName(pid: pid) else { return nil }
        let command = commandLine(pid: pid) ?? executable
        let ancestor = AncestorProcess(pid: pid, launchTime: launchTime, executable: executable, command: command)
        return (ancestor, Int32(bitPattern: info.pbi_ppid))
    }

    /// Executable name (last path segment): `proc_pidpath` gives the full path, and the matcher compares the name for equality.
    private static func executableName(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let path = String(cString: buffer)
        guard let name = path.split(separator: "/").last, !name.isEmpty else { return nil }
        return String(name)
    }

    /// Full command line (argv joined by spaces): `kern.procargs2` returns argc + NUL-separated
    /// argv (followed by the environment block, which is not read). Falls back to the executable name if unavailable.
    private static func commandLine(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buffer[0])
            | Int(buffer[1]) << 8
            | Int(buffer[2]) << 16
            | Int(buffer[3]) << 24
        guard argc > 0, argc < 10_000 else { return nil }

        var arguments: [String] = []
        var index = 4
        while index < size, arguments.count < argc {
            while index < size, buffer[index] == 0 { index += 1 }
            guard index < size else { break }
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        guard !arguments.isEmpty else { return nil }
        return arguments.joined(separator: " ")
    }
}
