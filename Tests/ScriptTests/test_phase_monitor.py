import pathlib
import subprocess
import sys
import tempfile
import threading
import time
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "Scripts" / "testing" / "phase_monitor.py"
SLEEPER = "import sys, time; time.sleep(float(sys.argv[1]))"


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


class PhaseMonitorTests(unittest.TestCase):
    """Real child-process integration tests: pin the monitor's two-state hang judgment and kill behavior.

    The production polling granularity of 5s would stretch each case to half a minute, so here --poll-seconds 0.3 speeds it up,
    and the thresholds and grace periods are reduced accordingly.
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

    def start_monitor(self, root_pid, **kw):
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
        proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(proc)
        return proc

    def wait_monitor(self, proc, timeout=15):
        proc.wait(timeout=timeout)
        self.procs.remove(proc)
        return (self.out / "monitor-exit.txt").read_text(encoding="utf-8")

    def test_startup_stall_is_reported_and_killed(self):
        # Runner start-hang shape: root process alive, log zero growth, no test process, no compilation.
        root = spawn_sleeper(60)
        self.procs.append(root)
        monitor = self.start_monitor(root.pid)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("terminated-stalled-run", exit_text)
        report = (self.out / "stall-report.txt").read_text(encoding="utf-8")
        self.assertIn("runner startup", report)
        self.assertNotEqual(root.wait(timeout=5), 0)

    def test_armed_stall_names_suspect_and_kills(self):
        # Case deadlock shape: banner already shown, test process alive, log frozen → name the last started line.
        self.log.write_text(
            "Test run started\n"
            "◇ Test hangTest() started.\n",
            encoding="utf-8")
        root = spawn_sleeper(60)
        fake_test = spawn_sleeper(60, arg_hint="runner.xctest")
        self.procs.extend([root, fake_test])
        monitor = self.start_monitor(root.pid)
        exit_text = self.wait_monitor(monitor)
        self.assertIn("terminated-stalled-run", exit_text)
        report = (self.out / "stall-report.txt").read_text(encoding="utf-8")
        self.assertIn("hangTest", report)
        self.assertNotEqual(root.wait(timeout=5), 0)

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

    def test_host_marker_written_for_deriveddata_app_shape(self):
        # hosted host-ready marker: a DerivedData path shape match writes a pid timestamp.
        marker = self.out / "host-ready"
        root = spawn_sleeper(4)
        fake_host = spawn_sleeper(
            4,
            arg_hint="~/Library/Developer/Xcode/DerivedData/Build/Products"
                     "/Debug/SlashVibe.app/Contents/MacOS/SlashVibeApp")
        self.procs.extend([root, fake_host])
        argv = [
            sys.executable, str(SCRIPT),
            "--root-pid", str(root.pid),
            "--log", str(self.log),
            "--out-dir", str(self.out),
            "--stall-seconds", "1",
            "--startup-stall-seconds", "60",
            "--kill-grace", "60",
            "--poll-seconds", "0.3",
            "--host-marker", str(marker),
        ]
        monitor = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(monitor)
        deadline = time.time() + 5
        while not marker.exists() and time.time() < deadline:
            time.sleep(0.1)
        self.assertTrue(marker.exists(), "A host shape match should write the ready marker")
        stamped_pid = marker.read_text(encoding="utf-8").split("\t")[1]
        self.assertEqual(int(stamped_pid), fake_host.pid)


if __name__ == "__main__":
    unittest.main()
