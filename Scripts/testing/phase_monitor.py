#!/usr/bin/env python3
"""Phase health monitor: one process per xcodebuild phase.

Merges the former stall monitor and host watcher, and closes the runner-startup
gap: a phase whose log stops growing is caught both before and after the test
banner appears.

Two states, one loop:

- STARTUP (banner not yet seen): log frozen ≥ --startup-stall-seconds while the
  xcodebuild root is alive, nothing is compiling, and no test banner has been
  written — this is the runner-startup hang variant (xcodebuild idles at ~0 CPU,
  no test process ever spawns, or a runner spawns but never writes its banner).
  The former monitor could never arm in this state, so the hang rode until the
  phase-timeout belt or a human intervened.
- ARMED (banner seen): log frozen ≥ --stall-seconds with a live test process
  and nothing compiling — the per-test deadlock case; the last unmatched
  "Test … started" line names the suspect.

Either state: report once (stall-report.txt + stderr banner + macOS
notification + stack samples of root and test processes — the hang site dies
with the restart, samples are the only evidence), then kill the process group
after --kill-grace unless the log resumes.

Hosted phases also pass --host-marker: while the marker is pending the loop
polls at 0.25s to timestamp the spawned test-host app, then drops back to the 5s
monitor cadence. Xcode launches the host out of band (ppid=1), outside
xcodebuild's process tree, so the host is told from another run's by the path of
this run's build products: --derived-data-path names it, or the monitor reads it
from the folder Xcode keeps the --project-path project's shared build in.

Compilers, test runners and test processes are matched inside xcodebuild's own
process tree (--root-pid and its descendants). Another test run on the same
machine, its compiler as well as its test process, counts for nothing here.

Exit reasons land in monitor-exit.txt (xcodebuild-exited / parent-exited /
terminated-stalled-run / stopped-by-script) and every poll rewrites
monitor-heartbeat.txt — the monitor died tracelessly once; the heartbeat is
what makes the next death visible.
"""

import argparse
import os
import plistlib
import signal
import subprocess
import sys
import time
import traceback
from xml.parsers.expat import ExpatError

POLL_SECONDS = 5.0
HOST_WATCH_POLL_SECONDS = 0.25
BANNER_CHUNK = 16384


def write_file(path, text):
    with open(path, "w", encoding="utf-8") as file:
        file.write(text)


def snapshot_processes():
    result = subprocess.run(
        ["ps", "-axo", "pid=,ppid=,stat=,etime=,command="],
        capture_output=True, text=True, check=False)
    entries = {}
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 4)
        if len(parts) != 5:
            continue
        try:
            entries[int(parts[0])] = (int(parts[1]), parts[2], parts[3], parts[4])
        except ValueError:
            continue
    return entries


def descendants_of(root_pid, ppid_of):
    # What this run's xcodebuild started, directly or through the build service and the test runner. A compile or a test process
    # anywhere else on the machine belongs to another run.
    children_of = {}
    for pid, ppid in ppid_of.items():
        children_of.setdefault(ppid, []).append(pid)
    found = set()
    frontier = [root_pid]
    while frontier:
        for child in children_of.get(frontier.pop(), []):
            if child not in found:
                found.add(child)
                frontier.append(child)
    return found


def elapsed_seconds(etime):
    # A process's age as ps prints it ([[dd-]hh:]mm:ss); None where ps prints none, as for kernel tasks.
    try:
        days = 0
        if "-" in etime:
            days, etime = etime.split("-", 1)
        seconds = 0
        for part in etime.split(":"):
            seconds = seconds * 60 + int(part)
        return int(days) * 86400 + seconds
    except ValueError:
        return None


def shared_derived_data_folder(project_path, root=None):
    # The folder Xcode keeps a project's shared build in. Xcode names it after the project path, which it records in the folder's
    # info.plist on the first build; xcodebuild writes the same file. None when the folder does not exist yet or Xcode keeps builds elsewhere.
    root = root or os.path.expanduser("~/Library/Developer/Xcode/DerivedData")
    try:
        names = sorted(os.listdir(root))
    except OSError:
        return None
    for name in names:
        try:
            with open(os.path.join(root, name, "info.plist"), "rb") as file:
                info = plistlib.load(file)
        except (OSError, ValueError, ExpatError):
            continue
        if info.get("WorkspacePath") == project_path:
            return os.path.join(root, name)
    return None


def is_test_process(command, stat):
    # kill-pending (X) and zombie (Z) processes are leftover hosts from a previous terminated run; they cannot advance and
    # cannot be killed (SIGKILL stays pending, waiting to be scheduled), so they must not count as "live test processes".
    if "X" in stat or "Z" in stat:
        return False
    # Shape matching is narrowed to the path features of real test processes: the bare substring "xctest" would falsely hit the command text
    # of agents' parallel shells (the word appears in grep/heredoc), causing false positives.
    if (".xctest" in command or "/usr/bin/xctest" in command
            or "XCTRunner" in command or "swiftpm-testing-helper" in command):
        return True
    # Xcode 27 hostless runner: the process command is the xctest executable under the Agents directory,
    # without a .xctest argument. Match by full path shape; a bare "xctest" still only hits shell command text.
    if "/Library/Xcode/Agents/xctest" in command:
        return True
    # The DerivedData path restriction excludes /Applications installed copies (apps the user launched themselves).
    return APP_SUFFIX in command and ("/DerivedData/" in command
                                      or "xcode-derived-data" in command)


def own_ancestry(ppid_of):
    # The monitor's own ancestor chain (script -> agent wrapper shell) cannot be the process under test at the same time;
    # its command text often contains strings like ".xctest" (heredoc/grep) and must be removed from the candidates.
    excluded = set()
    cursor = os.getpid()
    while cursor in ppid_of and cursor not in excluded:
        excluded.add(cursor)
        cursor = ppid_of[cursor]
    return excluded


def is_compiling(command):
    # Covers frontend sub-modes such as -c and -emit-module: emitting a module / implicit module builds
    # likewise produce no log output for a long time; this is normal build quiet, not a hung test case.
    return "swift-frontend -frontend" in command


def is_host_of(command, build_location):
    # The hosted test host: the app built for the tests. It runs from this run's build products, so their path tells it from the host of
    # another run and from an /Applications copy the user launched. Without a known location the path shape is all there is.
    if build_location:
        return APP_SUFFIX in command and build_location in command
    return APP_SUFFIX in command and ("/DerivedData/" in command or "xcode-derived-data" in command)


def suspect_test_line(lines):
    # The last "◇ Test … started" with no matching completion line is the suspected hung test case (Suite lines do not count).
    started = None
    for line in lines:
        if " started." in line and " Test " in line:
            started = line.strip()
        elif (" passed." in line or " failed." in line) and " Test " in line:
            started = None
    return started


def announce(out_dir, frozen_for, suspect, kill_grace):
    suspect_text = (suspect or "unknown (runner startup or no unmatched started line in log tail)").replace('"', "'")
    print("\n" + "=" * 64 + "\n"
          "SLASHVIBE TEST STALL: suspected hung test (runner start-up hang or test-case deadlock)\n"
          f"suspect: {suspect_text}\n"
          f"report: {os.path.join(out_dir, 'stall-report.txt')}\n"
          f"log frozen {frozen_for:.0f}s — terminating this run in {kill_grace}s unless it resumes\n"
          + "=" * 64 + "\n", file=sys.stderr, flush=True)
    try:
        subprocess.run(
            ["osascript", "-e",
             'display notification "{}" with title "SlashVibe suspected hung test"'.format(
                 suspect_text[:120])],
            capture_output=True, timeout=10)
    except Exception:
        pass


def report_stall(out_dir, frozen_for, tail, test_cmd, suspect):
    report_lines = [
        f"test stall suspected: log frozen {frozen_for:.0f}s"
        f" ({'test banner seen' if suspect is not None or test_cmd else 'no test banner yet — runner startup stall'})",
        f"suspect: {suspect or 'no unmatched started line in log tail'}",
        f"test process: {(test_cmd or 'none observed')[:200]}",
        "last log lines:",
    ] + [f"  {line}" for line in tail]
    write_file(os.path.join(out_dir, "stall-report.txt"), "\n".join(report_lines) + "\n")


def testing_has_started(log_path):
    # Test execution marker: swift-testing "Test run started" / XCTest "Test Suite …".
    # Only the log tail needs to be checked: the marker arms the monitor as soon as it appears (armed only flips one way).
    try:
        with open(log_path, "rb") as file:
            file.seek(0, os.SEEK_END)
            size = file.tell()
            file.seek(max(0, size - BANNER_CHUNK))
            chunk = file.read()
        return b"Test run started" in chunk or b"Test Suite" in chunk
    except OSError:
        return False


def read_tail(log_path, count=25):
    try:
        with open(log_path, "r", encoding="utf-8", errors="replace") as file:
            return file.read().splitlines()[-count:]
    except OSError:
        return []


def main(root_pid, log_path, out_dir, stall_seconds, startup_stall_seconds, kill_grace,
         poll_seconds, project_path=None, derived_data_path=None):
    last_size = -1
    last_progress = time.time()
    stall_reported_at = None
    armed = False
    host_marker_seen = HOST_MARKER is None
    build_location = derived_data_path or None
    location_unknown_reported = False

    while True:
        write_file(os.path.join(out_dir, "monitor-heartbeat.txt"), f"{time.time():.6f}\n")
        try:
            os.kill(root_pid, 0)
        except ProcessLookupError:
            return "xcodebuild-exited"
        try:
            os.kill(os.getppid(), 0)
        except ProcessLookupError:
            return "parent-exited"

        entries = snapshot_processes()
        ppid_of = {pid: ppid for pid, (ppid, _stat, _etime, _command) in entries.items()}
        excluded = own_ancestry(ppid_of)
        spawned = descendants_of(root_pid, ppid_of)
        if build_location is None and project_path:
            # xcodebuild writes the folder on its first build, so it can appear after this monitor started.
            build_location = shared_derived_data_folder(project_path)
        test_cmd = None
        test_pids = []
        compiling = False
        for pid, (_ppid, stat, _etime, command) in entries.items():
            if pid in excluded:
                continue
            if pid in spawned and is_compiling(command):
                compiling = True
            if (pid in spawned and is_test_process(command, stat)) or (
                    "X" not in stat and "Z" not in stat and is_host_of(command, build_location)):
                test_pids.append(pid)
                if test_cmd is None:
                    test_cmd = command

        if not host_marker_seen:
            # Of several hosts the newest is the one xcodebuild has just launched; kill-pending and zombie hosts are leftovers of a
            # terminated run. The hosted host matches the test-process shape too (the .app executable is the test host), so
            # test_pids must not be used to exclude it: excluding it would keep the marker from ever landing.
            hosts = []
            for pid, (_ppid, stat, etime, command) in entries.items():
                if pid not in excluded and "X" not in stat and "Z" not in stat and is_host_of(command, build_location):
                    age = elapsed_seconds(etime)
                    hosts.append((age if age is not None else float("inf"), pid))
            if hosts:
                if build_location is None and not location_unknown_reported:
                    location_unknown_reported = True
                    print("phase monitor: the folder of this run's build products is not known, so a hosted test host is matched "
                          "by path shape only, as another run's host on this machine would be", file=sys.stderr, flush=True)
                write_file(HOST_MARKER, f"{time.time():.6f}\t{min(hosts)[1]}\n")
                host_marker_seen = True

        try:
            size = os.path.getsize(log_path)
        except OSError:
            size = last_size

        now = time.time()
        if size != last_size:
            last_size = size
            last_progress = now
            stall_reported_at = None
        if not armed:
            armed = testing_has_started(log_path)
            if armed:
                last_progress = now
        frozen_for = now - last_progress

        if not compiling:
            threshold, suspect_source = (
                (stall_seconds, "test") if armed else (startup_stall_seconds, None))
            armed_stall = armed and test_cmd is not None
            startup_stall = not armed
            if frozen_for >= threshold and (armed_stall or startup_stall):
                tail = read_tail(log_path)
                suspect = suspect_test_line(tail) if suspect_source else None
                if stall_reported_at is None:
                    stall_reported_at = now
                    report_stall(out_dir, frozen_for, tail, test_cmd, suspect)
                    announce(out_dir, frozen_for, suspect, kill_grace)
                    for pid in [root_pid] + test_pids:
                        subprocess.run(
                            ["sample", str(pid), "2", "2", "-file",
                             os.path.join(out_dir, f"stall-sample-{pid}.txt")],
                            capture_output=True)
                elif now - stall_reported_at >= kill_grace and kill_grace > 0:
                    # xcodebuild makes itself a process group leader via setsid; terminating the group takes the test process tree with it.
                    try:
                        os.killpg(root_pid, signal.SIGTERM)
                    except OSError:
                        try:
                            os.kill(root_pid, signal.SIGTERM)
                        except OSError:
                            pass
                    return "terminated-stalled-run"

        # While the hosted-host marker has not landed, poll fast to keep timestamps precise; once it lands, return to the monitoring cadence.
        interval = HOST_WATCH_POLL_SECONDS if not host_marker_seen else poll_seconds
        time.sleep(interval)


def _parse_args():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root-pid", type=int, required=True)
    parser.add_argument("--log", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--stall-seconds", type=int, default=60,
                        help="ARMED-state per-test-case hang threshold (0 means the caller is responsible for not starting it)")
    parser.add_argument("--startup-stall-seconds", type=int, default=300,
                        help="STARTUP-state runner start-up hang threshold; must tolerate the "
                             "silent period of package resolution etc.")
    parser.add_argument("--kill-grace", type=int, default=15)
    parser.add_argument("--host-marker", default=None,
                        help="hosted-phase marker file for the test host app being ready")
    parser.add_argument("--project-path", default=None,
                        help="the project xcodebuild builds; the monitor finds the folder of its shared build from it")
    parser.add_argument("--derived-data-path", default=None,
                        help="where this run keeps its build products (--isolated); names the test host's path directly")
    parser.add_argument("--poll-seconds", type=float, default=POLL_SECONDS,
                        help="monitor polling interval (use a small value in tests to speed things up; production default 5s)")
    parser.add_argument("--app-suffix", default="/SlashVibe.app/Contents/MacOS/SlashVibeApp")
    return parser.parse_args()


if __name__ == "__main__":
    args = _parse_args()
    HOST_MARKER = args.host_marker
    APP_SUFFIX = args.app_suffix
    try:
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
        exit_reason = main(args.root_pid, args.log, args.out_dir,
                           args.stall_seconds, args.startup_stall_seconds,
                           args.kill_grace, args.poll_seconds,
                           args.project_path, args.derived_data_path)
    except SystemExit as code:
        write_file(os.path.join(args.out_dir, "monitor-exit.txt"),
                   f"exit: stopped-by-script({code.code}) at {time.time():.6f}\n")
        raise
    except BaseException:
        write_file(os.path.join(args.out_dir, "monitor-exit.txt"),
                   "exception:\n" + traceback.format_exc())
        raise
    write_file(os.path.join(args.out_dir, "monitor-exit.txt"),
               f"exit: {exit_reason} at {time.time():.6f}\n")
