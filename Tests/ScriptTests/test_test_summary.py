import contextlib
import importlib.util
import io
import os
import pathlib
import sys
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "Scripts" / "testing" / "test_summary.py"
SPEC = importlib.util.spec_from_file_location("test_summary", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)

os.environ["SLASHVIBE_TEST_SLOW_TEST_SECONDS"] = "0"

# Real console lines of one xcodebuild test phase (Swift Testing, Xcode 27.2). Five probes fail, and the
# result bundle of that very run recorded testsFailedCount 0: every failing expectation printed its ✘ line,
# while xctest logged "Failed to handle event" before each. Other lines of that log (build output, the
# xctest errors, ↳ comments) are left out; the parser skips anything that is not a result line.
FAILED_PHASE = """
◇ Test run started.
◇ Suite LostEventProbeTests started.
◇ Test a_commentDirectlyAboveExpectation() started.
✘ Test a_commentDirectlyAboveExpectation() recorded an issue at LostEventProbeTests.swift:11:9: Expectation failed: 1 == 2
↳ // A comment directly above the expectation.
✘ Test a_commentDirectlyAboveExpectation() failed after 0.003 seconds with 1 issue.
↳ /// Probe that carries a doc comment.
◇ Test b_codeLineAboveExpectation() started.
✘ Test b_codeLineAboveExpectation() recorded an issue at LostEventProbeTests.swift:18:9: Expectation failed: (value → 1) == 2
✘ Test b_codeLineAboveExpectation() failed after 0.001 seconds with 1 issue.
◇ Test c_noDocCommentNoCommentAbove() started.
✘ Test c_noDocCommentNoCommentAbove() recorded an issue at LostEventProbeTests.swift:24:9: Expectation failed: (phase → .disabled) == .onDemand
✘ Test c_noDocCommentNoCommentAbove() failed after 0.001 seconds with 1 issue.
◇ Test d_awaitOutsideExpectation() started.
✘ Test d_awaitOutsideExpectation() recorded an issue at LostEventProbeTests.swift:31:9: Expectation failed: (phase → .disabled) == .onDemand
✘ Test d_awaitOutsideExpectation() failed after 0.001 seconds with 1 issue.
◇ Test e_awaitInsideExpectation() started.
✘ Test e_awaitInsideExpectation() recorded an issue at LostEventProbeTests.swift:37:9: Expectation failed: await currentPhase() == .onDemand
✘ Test e_awaitInsideExpectation() failed after 0.001 seconds with 1 issue.
✘ Suite LostEventProbeTests failed after 0.008 seconds with 5 issues.
✘ Test run with 5 tests in 1 suite failed after 0.011 seconds with 5 issues.
"""

# Real lines of a passing phase: a parameterized test prints one line with its case count, not one per case.
PASSED_PHASE = """
◇ Suite DevicePluginLinkServerTests started.
✔ Test validHelloGetsHelloAckAndEvents() passed after 0.012 seconds.
✔ Suite DevicePluginLinkServerTests passed after 0.030 seconds.
◇ Suite PluginSDKConformanceTests started.
✔ Test protocolViolationsAreReported(kind:) with 2 test cases passed after 0.029 seconds.
✔ Test templatesRunUnderTheRealHost() passed after 8.411 seconds.
✔ Suite PluginSDKConformanceTests passed after 19.637 seconds.
✔ Test run with 234 tests in 22 suites passed after 35.929 seconds.
"""


def bundle(failed=(), tests=None, tests_count=None, action_failed=False):
    return {
        "started": "2026-12-01T18:16:52.375351+0800",
        "ended": "2026-12-01T18:17:00.000000+0800",
        "tests_count": tests_count,
        "warnings": "0",
        "action_failed": action_failed,
        "tests": list(tests or failed),
        "failed": list(failed),
    }


def summarize(the_bundle, the_log):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = MODULE.render(the_bundle, the_log, out)
    return code, out.getvalue()


class TestSummaryRawLogTest(unittest.TestCase):
    # The xcresult drops failure events on some machines (xcodebuild then exits 0): the raw log is the only
    # record of a failure, so the counts and the FAILED list come from it, and the disagreement is said.
    def test_failures_come_from_the_raw_log_when_the_bundle_dropped_them(self):
        log = MODULE.log_summary(FAILED_PHASE.splitlines(keepends=True))
        code, out = summarize(bundle(tests=[(0.1, "Success", "LostEventProbeTests/a_commentDirectlyAboveExpectation()")],
                                     tests_count=5), log)
        self.assertEqual(1, code)
        self.assertIn("leaf tests: 5  passed: 0  failed: 5", out)
        self.assertIn("disagree on failures: 0 vs 5", out)
        self.assertIn("X LostEventProbeTests/c_noDocCommentNoCommentAbove()", out)
        self.assertIn("LostEventProbeTests.swift:24:9: Expectation failed: (phase → .disabled) == .onDemand", out)

    def test_each_test_counts_once_under_its_suite(self):
        log = MODULE.log_summary(PASSED_PHASE.splitlines(keepends=True))
        self.assertEqual(
            [(0.012, "DevicePluginLinkServerTests/validHelloGetsHelloAckAndEvents()"),
             (0.029, "PluginSDKConformanceTests/protocolViolationsAreReported(kind:)"),
             (8.411, "PluginSDKConformanceTests/templatesRunUnderTheRealHost()")],
            log["tests"])
        self.assertEqual([], log["failed"])
        code, out = summarize(bundle(tests_count=234), log)
        self.assertEqual(0, code)
        self.assertIn("leaf tests: 3  passed: 3  failed: 0", out)
        self.assertNotIn("disagree", out)

    def test_suite_name_loses_the_quotes_the_log_prints(self):
        # Swift Testing prints a suite name in quotes; the bundle identifiers and --expect carry none.
        log = MODULE.log_summary([
            '◇ Suite "BrowserSignInState" started.\n',
            '✔ Test successSignsInAndBringsTheMenuForward() passed after 0.010 seconds.\n',
        ])
        self.assertEqual(
            [(0.01, "BrowserSignInState/successSignsInAndBringsTheMenuForward()")], log["tests"])

    def test_run_and_suite_lines_are_not_tests(self):
        log = MODULE.log_summary(FAILED_PHASE.splitlines(keepends=True))
        self.assertEqual(("5", "1", "failed", "0.011", "5"), log["run"])
        self.assertEqual(5, len(log["tests"]))
        self.assertEqual(5, len(log["failed"]))

    def test_bundle_is_used_when_the_log_holds_no_test_lines(self):
        dropped = (0.2, "Failed", "Suite/a()")
        code, out = summarize(bundle(failed=[dropped], tests=[(0.1, "Success", "Suite/b()"), dropped]), MODULE.log_summary([]))
        self.assertEqual(1, code)
        self.assertIn("no test lines in the raw log", out)
        self.assertIn("leaf tests: 2  passed: 1  failed: 1", out)
        self.assertIn("X Suite/a()", out)

    # A test the run skipped is neither passed nor failed: it did not run, and its reason is the record of why.
    def test_a_skipped_test_is_reported_with_its_reason_and_not_counted_as_passed(self):
        reason = "needs the firmware rendering library: run ./Scripts/firmware-screen/build_firmware_screen.sh"
        log = MODULE.log_summary([
            '◇ Suite DisplayCompositionTests started.\n',
            f'➜ Test theAgentReadsTheOptionTheUserChoseWithTheDeviceKeys() skipped: "{reason}"\n',
            '✔ Suite DisplayCompositionTests passed after 0.001 seconds.\n',
            '✔ Test run with 1 test in 1 suite passed after 0.003 seconds.\n',
        ])
        identifier = "DisplayCompositionTests/theAgentReadsTheOptionTheUserChoseWithTheDeviceKeys()"
        self.assertEqual([], log["tests"])
        self.assertEqual([(identifier, reason)], log["skipped"])
        code, out = summarize(bundle(tests=[(0.0, "Skipped", identifier)], tests_count=1), log)
        self.assertEqual(0, code)
        self.assertIn("leaf tests: 0  passed: 0  failed: 0  skipped: 1", out)
        self.assertIn(f"SKIPPED:", out)
        self.assertIn(f"~ {identifier} — {reason}", out)

    def test_the_skip_symbol_of_older_versions_is_read_too(self):
        log = MODULE.log_summary([
            '◇ Suite "BrowserSignInState" started.\n',
            '⚠\ufe0e Test needsASignedInSession() skipped\n',
        ])
        self.assertEqual([("BrowserSignInState/needsASignedInSession()", "")], log["skipped"])

    def test_a_skipped_bundle_leaf_is_not_passed_when_the_log_has_no_test_lines(self):
        the_bundle = bundle(tests=[(0.1, "Success", "Suite/b()"), (0.0, "Skipped", "Suite/c()")], tests_count=2)
        code, out = summarize(the_bundle, MODULE.log_summary([]))
        self.assertEqual(0, code)
        self.assertIn("leaf tests: 1  passed: 1  failed: 0  skipped: 1", out)
        self.assertIn("~ Suite/c()", out)

    def test_expect_matches_a_skipped_test(self):
        log = MODULE.log_summary([
            '◇ Suite DisplayCompositionTests started.\n',
            '➜ Test theAgentReadsTheOptionTheUserChoseWithTheDeviceKeys() skipped: "needs a library"\n',
        ])
        self.assertTrue(MODULE.expect_matches(
            "SlashVibeTests/DisplayCompositionTests/theAgentReadsTheOptionTheUserChoseWithTheDeviceKeys", None, log))

    def test_nothing_to_read_is_an_error(self):
        code, out = summarize(None, None)
        self.assertEqual(2, code)
        self.assertIn("no result bundle and no test lines", out)

    # --expect takes the <target>/<suite>/<test> identifier -only-testing: takes. The bundle names the suite
    # by its struct name; the console prints its display name, which may differ.
    def test_expect_matches_the_struct_name_the_bundle_records(self):
        the_bundle = bundle(tests=[(0.1, "Success", "BrowserSignInStateTests/successSignsInAndBringsTheMenuForward()")])
        self.assertTrue(MODULE.expect_matches(
            "SlashVibeTests/BrowserSignInStateTests/successSignsInAndBringsTheMenuForward", the_bundle, None))

    def test_expect_matches_the_display_name_the_log_prints(self):
        log = MODULE.log_summary([
            '◇ Suite "BrowserSignInState" started.\n',
            '✔ Test successSignsInAndBringsTheMenuForward() passed after 0.010 seconds.\n',
        ])
        self.assertTrue(MODULE.expect_matches(
            "SlashVibeTests/BrowserSignInStateTests/successSignsInAndBringsTheMenuForward", None, log))

    # -only-testing: takes a suite alone; its tests then run, and the identifier matches them.
    def test_expect_matches_the_tests_of_the_suite_it_stops_at(self):
        the_bundle = bundle(tests=[(0.1, "Success", "AgentMonitoringRuntimeTests/afterSuspendAndResume()")])
        self.assertTrue(MODULE.expect_matches("SlashVibeTests/AgentMonitoringRuntimeTests", the_bundle, None))

    def test_expect_rejects_a_suite_whose_tests_did_not_run(self):
        the_bundle = bundle(tests=[(0.1, "Success", "HookLaneTests/aQuestionIsAnswered()")])
        self.assertFalse(MODULE.expect_matches("SlashVibeTests/AgentMonitoringRuntimeTests", the_bundle, None))

    def test_expect_rejects_another_test_and_the_container_only(self):
        the_bundle = bundle(tests=[(0.0, "Success", "SlashVibeTests.xctest")])
        log = MODULE.log_summary([
            '◇ Suite "BrowserSignInState" started.\n',
            '✔ Test successSignsInAndBringsTheMenuForward() passed after 0.010 seconds.\n',
        ])
        self.assertFalse(MODULE.expect_matches(
            "SlashVibeTests/BrowserSignInStateTests/anotherTest", the_bundle, log))


if __name__ == "__main__":
    unittest.main()
