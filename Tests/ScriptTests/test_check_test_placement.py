import contextlib
import importlib.util
import io
import pathlib
import sys
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "Scripts" / "checks" / "check_test_placement.py"
SPEC = importlib.util.spec_from_file_location("check_test_placement", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


class ReasonsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.file = pathlib.Path(self._tmp.name) / "SomeTests.swift"

    def tearDown(self):
        self._tmp.cleanup()

    def reasons(self, body: str):
        self.file.write_text("@Suite struct SomeTests {\n" + body + "\n}\n", encoding="utf-8")
        return MODULE.reasons_in(self.file)

    def test_a_flat_file_that_reaches_a_real_resource_is_named(self):
        self.assertIn("a socket", self.reasons("let fd = socket(AF_UNIX, SOCK_STREAM, 0)"))
        self.assertIn("a socket", self.reasons("connect(fd, &address, length)"))
        self.assertIn("a process", self.reasons("let process = Process()"))
        self.assertIn("a process", self.reasons("NSWorkspace.shared.frontmostApplication"))
        self.assertIn("OS event delivery", self.reasons("DispatchSource.makeTimerSource()"))

    def test_our_own_methods_and_faked_output_are_not_a_real_resource(self):
        self.assertEqual(self.reasons("await client.connect(to: url)"), [])
        self.assertEqual(self.reasons('let output = "/usr/sbin/lsof -F pfn"'), [])
        self.assertEqual(self.reasons("workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)"), [])
        self.assertEqual(self.reasons("// let fd = socket(AF_UNIX, SOCK_STREAM, 0)"), [])

    def test_sleeping_inside_a_polling_loop_waits_on_a_condition(self):
        self.assertEqual(self.reasons(
            "while Date() < deadline {\n"
            "    if await predicate() { return true }\n"
            "    try? await Task.sleep(for: .milliseconds(10))\n"
            "}"
        ), [])
        self.assertEqual(self.reasons(
            "while !(await condition()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }\n"
            "#expect(await condition())"
        ), [])

    def test_an_assertion_right_after_a_fixed_sleep_rests_on_real_time(self):
        self.assertEqual(self.reasons(
            "try await Task.sleep(for: .milliseconds(200))\n"
            "#expect(await port.pendingCalls.count == 1)"
        ), ["a fixed sleep before an assertion"])
        self.assertEqual(self.reasons(
            "try? await Task.sleep(for: .milliseconds(250)); #expect(counter.value == 2)"
        ), ["a fixed sleep before an assertion"])

class SupportFolderTests(unittest.TestCase):
    # The hostless target compiles the shared Support folder without linking the app module.
    def test_a_support_file_may_need_the_application_layer_but_not_the_app_module(self):
        with tempfile.TemporaryDirectory() as tmp:
            support = pathlib.Path(tmp) / "Support"
            (support / "AgentMonitoring").mkdir(parents=True)
            (support / "AgentMonitoring" / "Doubles.swift").write_text(
                "@testable import SlashVibeApplication\n", encoding="utf-8")
            self.assertEqual([], MODULE.support_files_needing_the_app_module(support))
            (support / "AgentMonitoring" / "Scenario.swift").write_text(
                "import Foundation\n@testable import SlashVibeApp\n", encoding="utf-8")
            self.assertEqual(
                ["AgentMonitoring/Scenario.swift"], MODULE.support_files_needing_the_app_module(support))


class EnforcementTests(unittest.TestCase):
    # Agent Monitor's folders are held to the rule (ENFORCED in the script): a finding there fails the run. Another folder is
    # listed only, also one whose name merely starts the same way, and a file under Integration/ is in its layer.

    SOCKET_TEST = (
        "@Suite struct SocketTests {\n"
        "    @Test func opens() { let fd = socket(AF_UNIX, SOCK_STREAM, 0) }\n"
        "}\n"
    )

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._tmp.name)
        feature = self.root / "Tests" / "SlashVibeLogicTests" / "App"
        for name in ("AgentMonitor", "AgentMonitorExtras", "Voice"):
            (feature / name).mkdir(parents=True)
            (feature / name / "SocketTests.swift").write_text(self.SOCKET_TEST, encoding="utf-8")
        (feature / "AgentMonitor" / "Integration").mkdir()
        (feature / "AgentMonitor" / "Integration" / "Scenario.swift").write_text(self.SOCKET_TEST, encoding="utf-8")
        (self.root / "Tests" / "SlashVibeTests" / "Support").mkdir(parents=True)
        self.saved = (MODULE.ROOT, MODULE.TESTS)
        MODULE.ROOT, MODULE.TESTS = self.root, self.root / "Tests"

    def tearDown(self):
        MODULE.ROOT, MODULE.TESTS = self.saved
        self._tmp.cleanup()

    def run_check(self, *arguments):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = MODULE.main(list(arguments))
        return code, out.getvalue(), err.getvalue()

    def test_a_flat_file_in_a_held_folder_fails_the_run_and_names_the_file(self):
        code, out, err = self.run_check()
        self.assertEqual(1, code)
        self.assertEqual(1, err.count("test placement violation"))
        self.assertIn(
            "test placement violation: Tests/SlashVibeLogicTests/App/AgentMonitor/SocketTests.swift is a flat", err)
        for other in ("App/AgentMonitorExtras", "App/Voice"):
            self.assertIn(f"Tests/SlashVibeLogicTests/{other}", out)

    def test_with_report_a_held_folder_is_listed_and_the_run_passes(self):
        code, out, err = self.run_check("--report")
        self.assertEqual(0, code)
        self.assertEqual("", err)
        self.assertIn("Tests/SlashVibeLogicTests/App/AgentMonitor ", out)


if __name__ == "__main__":
    unittest.main()
