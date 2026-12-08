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

    def test_the_declaration_of_a_doubles_method_is_not_a_real_resource(self):
        self.assertEqual(self.reasons("func connect() { connected = true }"), [])
        self.assertEqual(self.reasons("private func listen() async { await didListen() }"), [])
        self.assertEqual(self.reasons('    func popen() -> String { "" }'), [])

    def test_a_sleep_inside_a_polling_loop_is_not_a_fixed_sleep_before_an_assertion(self):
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
        self.assertEqual(self.reasons(
            "for _ in 0..<30 where events.isEmpty { try await Task.sleep(for: .milliseconds(1)) }\n"
            "#expect(events.isEmpty)"
        ), [])

    def test_an_assertion_right_after_a_fixed_sleep_rests_on_real_time(self):
        self.assertEqual(self.reasons(
            "try await Task.sleep(for: .milliseconds(200))\n"
            "#expect(await port.pendingCalls.count == 1)"
        ), ["a fixed sleep before an assertion"])
        self.assertEqual(self.reasons(
            "try? await Task.sleep(for: .milliseconds(250)); #expect(counter.value == 2)"
        ), ["a fixed sleep before an assertion"])


class PollingLoopTests(unittest.TestCase):
    # A wait on a condition goes through eventuallyHolds. A loop that sleeps in a test file is reported at the line of its
    # header, wherever its header and its sleep are written, unless it says what it is right above it.

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.file = pathlib.Path(self._tmp.name) / "SomeTests.swift"

    def tearDown(self):
        self._tmp.cleanup()

    def loops(self, body: str):
        self.file.write_text("@Suite struct SomeTests {\n" + body + "\n}\n", encoding="utf-8")
        return MODULE.polling_loops_in(self.file)

    def test_a_loop_that_sleeps_until_a_condition_holds_is_the_file_s_own(self):
        # The line is the header's own, counted from the file's first line.
        own = [(2, "a polling loop of its own")]
        self.assertEqual([(3, "a polling loop of its own")], self.loops(
            "    func wait() async {\n"
            "        while Date() < deadline {\n"
            "            if await predicate() { return true }\n"
            "            try? await Task.sleep(for: .milliseconds(10))\n"
            "        }\n"
            "    }"
        ))
        self.assertEqual(own, self.loops(
            "        for _ in 0..<40 {\n"
            "            if canConnect(to: path) { break }\n"
            "            try await Task.sleep(for: .milliseconds(25))\n"
            "        }"
        ))
        self.assertEqual(own, self.loops(
            "        repeat {\n"
            "            try await Task.sleep(for: .milliseconds(25))\n"
            "        } while !done"
        ))
        self.assertEqual(own, self.loops(
            "        while await coordinator.latestSnapshot() != nil,\n"
            "              Date() < deadline {\n"
            "            try await Task.sleep(for: .milliseconds(10))\n"
            "        }"
        ))
        self.assertEqual(own, self.loops(
            "        while Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }"
        ))

    def test_a_loop_that_is_not_a_wait_on_a_condition_says_what_it_is_above_it(self):
        settle = (
            "        while batches.count != last {\n"
            "            last = batches.count\n"
            "            try? await Task.sleep(for: .milliseconds(quietMilliseconds))\n"
            "        }"
        )
        self.assertEqual([], self.loops(
            "        // wait-exempt: a quiet period: no batch has arrived for `quietMilliseconds`.\n" + settle))
        self.assertEqual([(3, "a wait-exempt marker without a reason")], self.loops(
            "        // wait-exempt:\n" + settle))
        self.assertEqual([(3, "a polling loop of its own")], self.loops(
            "        // The consumer takes a batch on its own schedule.\n" + settle))

    def test_a_sleep_outside_the_loop_is_not_in_it(self):
        self.assertEqual([], self.loops(
            "        while !buffer.isEmpty {\n"
            "            tick()\n"
            "        }\n"
            "        if started {\n"
            "            try await Task.sleep(for: .seconds(1))\n"
            "        }"
        ))

    def test_a_loop_over_elements_paces_them_and_is_not_a_wait(self):
        self.assertEqual([], self.loops(
            "        for await event in stream {\n"
            "            handle(event)\n"
            "            try await Task.sleep(for: .milliseconds(5))\n"
            "        }"
        ))
        self.assertEqual([], self.loops(
            "        for line in lines {\n"
            "            try await Task.sleep(for: .milliseconds(5))\n"
            "        }"
        ))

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
    # Agent Monitor's folders and the Device folders are held to the rule (ENFORCED in the script): a finding there fails
    # the run. Another folder is listed only, also one whose name merely starts the same way, and a file under
    # Integration/ is in its layer.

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
        for parent in (self.root / "Tests" / "SlashVibeLogicTests", self.root / "Tests" / "SlashVibeTests"):
            (parent / "Device").mkdir(parents=True)
            (parent / "Device" / "SocketTests.swift").write_text(self.SOCKET_TEST, encoding="utf-8")
        extras = self.root / "Tests" / "SlashVibeLogicTests" / "DeviceExtras"
        extras.mkdir()
        (extras / "SocketTests.swift").write_text(self.SOCKET_TEST, encoding="utf-8")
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
        self.assertEqual(3, err.count("test placement violation"))
        self.assertIn(
            "test placement violation: Tests/SlashVibeLogicTests/App/AgentMonitor/SocketTests.swift is a flat", err)
        self.assertIn(
            "test placement violation: Tests/SlashVibeLogicTests/Device/SocketTests.swift is a flat", err)
        self.assertIn(
            "test placement violation: Tests/SlashVibeTests/Device/SocketTests.swift is a flat", err)
        for other in ("App/AgentMonitorExtras", "App/Voice", "DeviceExtras"):
            self.assertIn(f"Tests/SlashVibeLogicTests/{other}", out)

    def test_with_report_a_held_folder_is_listed_and_the_run_passes(self):
        code, out, err = self.run_check("--report")
        self.assertEqual(0, code)
        self.assertEqual("", err)
        self.assertIn("Tests/SlashVibeLogicTests/App/AgentMonitor ", out)


class WaitEnforcementTests(unittest.TestCase):
    # Agent Monitor's folders, the Device folders and the shared Support folder are held to the wait rule (WAIT_ENFORCED in
    # the script): a polling loop there fails the run and names the line. Another folder is listed only. A loop that says
    # what it is, and the shared wait itself, are no finding.

    POLLING_TEST = (
        "@Suite struct PollingTests {\n"
        "    @Test func waits() async {\n"
        "        while Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }\n"
        "    }\n"
        "}\n"
    )
    SETTLE = (
        "func settle() async {\n"
        "    // wait-exempt: a quiet period: no batch has arrived for `quietMilliseconds`.\n"
        "    while batches.count != last {\n"
        "        try? await Task.sleep(for: .milliseconds(150))\n"
        "    }\n"
        "}\n"
    )
    SHARED_WAIT = (
        "func eventuallyHolds(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {\n"
        "    while !(await condition()) { try? await Task.sleep(for: .milliseconds(10)) }\n"
        "    return true\n"
        "}\n"
    )

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._tmp.name)
        feature = self.root / "Tests" / "SlashVibeLogicTests" / "App"
        for name in ("AgentMonitor", "AgentMonitorExtras", "Voice"):
            (feature / name).mkdir(parents=True)
            (feature / name / "PollingTests.swift").write_text(self.POLLING_TEST, encoding="utf-8")
        for parent in (self.root / "Tests" / "SlashVibeLogicTests", self.root / "Tests" / "SlashVibeTests"):
            (parent / "Device").mkdir(parents=True)
            (parent / "Device" / "PollingTests.swift").write_text(self.POLLING_TEST, encoding="utf-8")
        extras = self.root / "Tests" / "SlashVibeLogicTests" / "DeviceExtras"
        extras.mkdir()
        (extras / "PollingTests.swift").write_text(self.POLLING_TEST, encoding="utf-8")
        (feature / "AgentMonitor" / "Integration").mkdir()
        (feature / "AgentMonitor" / "Integration" / "Scenario.swift").write_text(self.POLLING_TEST, encoding="utf-8")
        support = self.root / "Tests" / "SlashVibeTests" / "Support"
        (support / "AgentMonitoring").mkdir(parents=True)
        (support / "EventuallyHolds.swift").write_text(self.SHARED_WAIT, encoding="utf-8")
        (support / "AgentMonitoring" / "Recorder.swift").write_text(self.SETTLE, encoding="utf-8")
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

    def test_a_polling_loop_in_a_held_folder_fails_the_run_and_names_the_line(self):
        code, out, err = self.run_check()
        self.assertEqual(1, code)
        self.assertEqual(4, err.count("test wait violation"))
        self.assertEqual(0, err.count("test placement violation"))
        self.assertIn(
            "test wait violation: Tests/SlashVibeLogicTests/App/AgentMonitor/PollingTests.swift carries a polling loop of "
            "its own at line 3", err)
        self.assertIn("test wait violation: Tests/SlashVibeLogicTests/App/AgentMonitor/Integration/Scenario.swift", err)
        self.assertIn("test wait violation: Tests/SlashVibeLogicTests/Device/PollingTests.swift", err)
        self.assertIn("test wait violation: Tests/SlashVibeTests/Device/PollingTests.swift", err)
        for other in ("App/AgentMonitorExtras", "App/Voice", "DeviceExtras"):
            self.assertIn(f"Tests/SlashVibeLogicTests/{other}", out)
        self.assertNotIn("SlashVibeTests/Support", out)

    def test_with_report_a_held_folder_is_listed_and_the_run_passes(self):
        code, out, err = self.run_check("--report")
        self.assertEqual(0, code)
        self.assertEqual("", err)
        self.assertIn("Tests/SlashVibeLogicTests/App/AgentMonitor ", out)
        self.assertIn("Tests/SlashVibeLogicTests/App/AgentMonitor/Integration", out)


if __name__ == "__main__":
    unittest.main()
