import importlib.util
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


if __name__ == "__main__":
    unittest.main()
