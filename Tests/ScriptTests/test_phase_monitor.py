import importlib.util
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import threading
import time
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "Scripts" / "testing" / "phase_monitor.py"
SLEEPER = "import sys, time; time.sleep(float(sys.argv[1]))"
HOST = "/SlashVibe.app/Contents/MacOS/SlashVibeApp"
DERIVED_DATA = "/Users/someone/Library/Developer/Xcode/DerivedData"
# Where the build products of the runs in these tests live. No real run keeps its products there, so a hosted test host of a real
# run on the machine is never taken for one of these runs'.
BUILD_LOCATION = "/phase-monitor-tests/DerivedData"


def spawn_sleeper(seconds, arg_hint=None):
    argv = [sys.executable, "-c", SLEEPER, str(seconds)]
    if arg_hint:
        argv.append(arg_hint)
    proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # Reap the exited child process immediately: if not reaped it leaves a zombie, and a zombie is still visible to kill(pid,0),
    # so the monitor would treat a dead root process as alive (in production, xcodebuild's parent shell waits
    # immediately, so there is no such problem).
    threading.Thread(target=proc.wait, daemon=True).start()
    return proc


def spawn_root(seconds, child_hints):
    # A root that starts one sleeping child per hint, each with the hint on its command line, and takes its children down when it
    # ends: the shape of xcodebuild with the build service's compiler or the test runner under it. The hints stay off the root's own
    # command line. The children live as long as the root: the monitor samples the root and the test process for several seconds
    # before it terminates a stalled run, and the test process has to be there until then.
    script = (
        "import signal, subprocess, sys, time\n"
        # 143 is the exit status of a process terminated by SIGTERM, so the test can tell the monitor's kill from a natural end.
        "signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))\n"
        f"children = [subprocess.Popen([sys.executable, '-c', 'import time;time.sleep(60)', hint],\n"
        "                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n"
        f"            for hint in {child_hints!r}]\n"
        "try:\n"
        f"    time.sleep({seconds!r})\n"
        "finally:\n"
        "    for child in children:\n"
        "        child.kill()\n"
    )
    proc = subprocess.Popen([sys.executable, "-c", script],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    threading.Thread(target=proc.wait, daemon=True).start()
    return proc


def load_monitor_module():
    spec = importlib.util.spec_from_file_location("phase_monitor", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PhaseMonitorTests(unittest.TestCase):
    """Real child-process integration tests: pin the monitor's two-state hang judgment and kill behavior.

    The production polling granularity of 5s would stretch each case to half a minute, so here --poll-seconds 0.3 speeds it up,
    and the thresholds and grace periods are reduced accordingly.

    Every case may run while another test run is on the machine: nothing here is told from that run's processes by shape alone.
    """

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.out = pathlib.Path(self._tmp.name)
        self.log = self.out / "build.log"
        self.log.write_text("", encoding="utf-8")
        self.procs = []

    def tearDown(self):
        for proc in self.procs:
            proc.kill()
        self._tmp.cleanup()

    def start_monitor(self, root_pid, marker=None, derived_data=BUILD_LOCATION, **kw):
        argv = [
            sys.executable, str(SCRIPT),
            "--root-pid", str(root_pid),
            "--log", str(self.log),
            "--out-dir", str(self.out),
            "--stall-seconds", str(kw.get("stall", 1)),
            "--startup-stall-seconds", str(kw.get("startup", 1)),
            "--kill-grace", str(kw.get("grace", 1)),
            "--poll-seconds", "0.3",
        ]
        if marker:
            argv += ["--host-marker", str(marker)]
        # False leaves the location out, for the case that has the monitor match a host by path shape alone.
        if derived_data:
            argv += ["--derived-data-path", derived_data]
        proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(proc)
        return proc

    def wait_monitor(self, proc, timeout=15):
        proc.wait(timeout=timeout)
        self.procs.remove(proc)
        return (self.out / "monitor-exit.txt").read_text(encoding="utf-8")

    def test_startup_stall_is_reported_and_killed(self):
        # Runner start-hang shape: root process alive, log zero growth, no test process of this run, no compilation. A test runner
        # of another run on the machine is not this run's: the report still names the runner start-up, with no test process.
        self.procs.append(spawn_sleeper(6, arg_hint="runner.xctest"))
        root = spawn_sleeper(60)
        self.procs.append(root)
        monitor = self.start_monitor(root.pid)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("terminated-stalled-run", exit_text)
        report = (self.out / "stall-report.txt").read_text(encoding="utf-8")
        self.assertIn("runner startup", report)
        self.assertIn("test process: none observed", report)
        self.assertNotEqual(root.wait(timeout=5), 0)

    def test_a_compile_of_another_run_does_not_hide_a_startup_stall(self):
        # The same freeze while another run compiles on the machine: that compile is not this run's build quiet.
        self.procs.append(spawn_sleeper(6, arg_hint="swift-frontend -frontend -c other-run.swift"))
        root = spawn_sleeper(60)
        self.procs.append(root)
        monitor = self.start_monitor(root.pid)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("terminated-stalled-run", exit_text)
        self.assertTrue((self.out / "stall-report.txt").exists())

    def test_a_compile_of_this_run_hides_a_startup_stall(self):
        # The same freeze while this run's compiler is at work under xcodebuild: normal build quiet, no report.
        root = spawn_root(3, ["swift-frontend -frontend -c own.swift"])
        self.procs.append(root)
        monitor = self.start_monitor(root.pid)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("xcodebuild-exited", exit_text)
        self.assertFalse((self.out / "stall-report.txt").exists())

    def test_armed_stall_names_suspect_and_kills(self):
        # Case deadlock shape: banner already shown, this run's test process alive under xcodebuild, log frozen → name the last started line.
        self.log.write_text(
            "Test run started\n"
            "◇ Test hangTest() started.\n",
            encoding="utf-8")
        root = spawn_root(60, ["runner.xctest"])
        self.procs.append(root)
        monitor = self.start_monitor(root.pid)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("terminated-stalled-run", exit_text)
        report = (self.out / "stall-report.txt").read_text(encoding="utf-8")
        self.assertIn("hangTest", report)
        self.assertIn("runner.xctest", report)
        self.assertNotEqual(root.wait(timeout=5), 0)

    def test_armed_stall_waits_for_this_runs_test_process(self):
        # The banner is shown and the log frozen, but this run has no test process while another run's is alive: no stall of this run.
        self.log.write_text(
            "Test run started\n"
            "◇ Test hangTest() started.\n",
            encoding="utf-8")
        self.procs.append(spawn_sleeper(6, arg_hint="runner.xctest"))
        root = spawn_sleeper(3)
        self.procs.append(root)
        monitor = self.start_monitor(root.pid, grace=60)
        exit_text = self.wait_monitor(monitor, timeout=20)
        self.assertIn("xcodebuild-exited", exit_text)
        self.assertFalse((self.out / "stall-report.txt").exists())

    def test_log_growth_resumes_and_run_survives_report(self):
        # Freeze already reported but the log resumes growing: do not kill; the monitor wraps up after the root process exits naturally.
        writer = subprocess.Popen(
            [sys.executable, "-c",
             "import time, sys\n"
             "time.sleep(1.2)\n"
             "open(sys.argv[1], 'a').write('progress\\n')\n"
             "time.sleep(3)\n"
             "open(sys.argv[1], 'a').write('done\\n')\n",
             str(self.log)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(writer)
        root = spawn_sleeper(5)
        self.procs.append(root)
        monitor = self.start_monitor(root.pid, grace=60)
        exit_text = self.wait_monitor(monitor, timeout=20)
        self.assertIn("xcodebuild-exited", exit_text)
        self.assertTrue((self.out / "stall-report.txt").exists(),
                        "A report should have been written within the freeze window")
        self.assertEqual(root.wait(timeout=5), 0)

    def test_healthy_startup_never_reports(self):
        # Root process lifetime (1.0s) is shorter than the start-freeze threshold (2s): no report throughout, wraps up naturally.
        root = spawn_sleeper(1.0)
        self.procs.append(root)
        monitor = self.start_monitor(root.pid, startup=2)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("xcodebuild-exited", exit_text)
        self.assertFalse((self.out / "stall-report.txt").exists())

    def test_host_marker_names_this_runs_host(self):
        # Two hosted runs on one machine. Xcode launches the hosts out of band, so the path of this run's build products is what
        # tells this run's host from the other run's, which was there first.
        marker = self.out / "host-ready"
        other_host = spawn_sleeper(6, arg_hint=f"{DERIVED_DATA}/SlashVibe-other/Build/Products/Debug{HOST}")
        root = spawn_sleeper(6)
        host = spawn_sleeper(6, arg_hint=f"{DERIVED_DATA}/SlashVibe-thisrun/Build/Products/Debug{HOST}")
        self.procs += [other_host, root, host]
        monitor = self.start_monitor(
            root.pid, marker=marker, derived_data=f"{DERIVED_DATA}/SlashVibe-thisrun")
        deadline = time.time() + 5
        while not marker.exists() and time.time() < deadline:
            time.sleep(0.1)
        self.assertTrue(marker.exists(), "This run's host should write the ready marker")
        stamped_pid = marker.read_text(encoding="utf-8").split("\t")[1]
        self.assertEqual(int(stamped_pid), host.pid)

    def test_host_marker_is_still_written_when_the_build_folder_is_unknown(self):
        # Without a known build folder the host is matched by path shape only, so the marker does not go missing.
        marker = self.out / "host-ready"
        root = spawn_sleeper(6)
        self.procs.append(spawn_sleeper(6, arg_hint=f"{DERIVED_DATA}/SlashVibe-somewhere/Build/Products/Debug{HOST}"))
        self.procs.append(root)
        monitor = self.start_monitor(root.pid, marker=marker, derived_data=False)
        deadline = time.time() + 5
        while not marker.exists() and time.time() < deadline:
            time.sleep(0.1)
        self.assertTrue(marker.exists(), "A host shape match should write the ready marker")

    def test_shared_build_folder_is_the_one_xcode_recorded_for_the_project(self):
        # Xcode names the folder after the project and records the project path in the folder's info.plist.
        module = load_monitor_module()
        root = self.out / "DerivedData"
        for name, project in [("SlashVibe-first", "/Users/someone/first/Fake.xcodeproj"),
                              ("SlashVibe-second", "/Users/someone/second/Fake.xcodeproj")]:
            (root / name).mkdir(parents=True)
            with open(root / name / "info.plist", "wb") as file:
                plistlib.dump({"WorkspacePath": project}, file)
        (root / "SlashVibe-unrelated").mkdir()
        self.assertEqual(module.shared_derived_data_folder("/Users/someone/second/Fake.xcodeproj", root=str(root)),
                         str(root / "SlashVibe-second"))
        self.assertIsNone(module.shared_derived_data_folder("/Users/someone/third/Fake.xcodeproj", root=str(root)))
        self.assertIsNone(module.shared_derived_data_folder("/Users/someone/first/Fake.xcodeproj",
                                                            root=str(self.out / "nowhere")))

    def test_a_processes_age_reads_from_the_shape_ps_prints(self):
        module = load_monitor_module()
        self.assertEqual(module.elapsed_seconds("01:02:03"), 3723)
        self.assertEqual(module.elapsed_seconds("2-00:00:01"), 172801)
        self.assertEqual(module.elapsed_seconds("45"), 45)
        self.assertIsNone(module.elapsed_seconds("-"))


if __name__ == "__main__":
    unittest.main()
