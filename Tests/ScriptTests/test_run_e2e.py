import contextlib
import importlib.util
import io
import pathlib
import sys
import unittest
from unittest import mock

E2E = pathlib.Path(__file__).resolve().parents[2] / "Scripts" / "testing" / "e2e"
sys.path.insert(0, str(E2E))
SPEC = importlib.util.spec_from_file_location("run_e2e", E2E / "run_e2e.py")
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)
sys.path.pop(0)


def harness(name, *, scenario=True, installed=True):
    """A harness with nothing behind it: whether it has a scenario and whether its program is installed is all that matters."""
    program = MODULE.Program(
        f"the {name} program",
        lambda: f"/usr/bin/{name}" if installed else None,
        lambda found: "1.0")
    return MODULE.AgentHarness(
        name=name, agent="some-agent", program=program, setup=f"what {name} puts together",
        scenario="what is verified" if scenario else None,
        why_no_scenario="" if scenario else "no scenario is written for it yet",
        start=(lambda sandbox: (None, None)) if scenario else None)


class HarnessPlanTest(unittest.TestCase):
    # The end-to-end run is on demand: the plan says what will run and what will not before anything does.
    def setUp(self):
        self.saved = MODULE.HARNESSES
        MODULE.HARNESSES = {
            "ready": harness("ready"),
            "no-scenario": harness("no-scenario", scenario=False),
            "not-installed": harness("not-installed", installed=False),
        }

    def tearDown(self):
        MODULE.HARNESSES = self.saved

    def plan(self, requested):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            plan = MODULE.print_plan(MODULE.selected_harnesses(requested), requested is not None)
        return plan, out.getvalue()

    def test_without_a_request_every_harness_with_a_scenario_is_selected(self):
        selected = [h.name for h in MODULE.selected_harnesses(None)]
        self.assertEqual(["ready", "not-installed"], selected)

    def test_the_plan_says_what_each_running_harness_puts_together(self):
        (running, held), out = self.plan(["ready"])
        self.assertEqual(["ready"], [h.name for h in running])
        self.assertEqual([], held)
        for line in ("harnesses that will run:", "ready (some-agent)", "drives: the ready program 1.0",
                     "for real: what ready puts together", "replaced:", "scenario: what is verified"):
            self.assertIn(line, out)
        self.assertIn("no-scenario (some-agent), not-installed (some-agent): not selected", out)

    def test_a_harness_nobody_asked_for_is_skipped_with_its_reason(self):
        (running, held), out = self.plan(None)
        self.assertEqual(["ready"], [h.name for h in running])
        self.assertEqual(["not-installed"], [h.name for h, _ in held])
        self.assertIn("it drives the not-installed program, which is not installed", out)
        self.assertIn("— not asked for, so skipped", out)

    def test_a_harness_that_was_asked_for_is_reported_not_skipped(self):
        (running, held), out = self.plan(["no-scenario", "not-installed"])
        self.assertEqual([], running)
        self.assertEqual(["no-scenario", "not-installed"], [h.name for h, _ in held])
        self.assertIn("no-scenario (some-agent): no scenario is written for it yet", out)
        self.assertNotIn("not asked for, so skipped", out)

    def test_the_verdict_is_incomplete_when_an_asked_for_harness_could_not_run(self):
        held = [("no-scenario", "no scenario is written for it yet")]
        self.assertEqual("INCOMPLETE", MODULE.verdict([], held))
        self.assertEqual("PASS", MODULE.verdict([], []))
        self.assertEqual("FAIL", MODULE.verdict(["ready"], held))

    def test_a_run_whose_asked_for_harnesses_cannot_run_ends_with_an_incomplete_verdict(self):
        out = io.StringIO()
        with mock.patch.object(MODULE, "missing_app_prerequisites", return_value=[]), contextlib.redirect_stdout(out):
            code = MODULE.main(["--harnesses", "no-scenario"])
        self.assertEqual(2, code)
        lines = [line for line in out.getvalue().splitlines() if line]
        self.assertEqual("nothing to run.", lines[-3])
        self.assertEqual("asked for, not run: no-scenario — no scenario is written for it yet", lines[-2])
        self.assertEqual("RESULT: INCOMPLETE (0 harnesses run, 0.0s); 1 asked-for harness did not run", lines[-1])

    def test_an_unknown_harness_is_refused_before_anything_runs(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = MODULE.main(["--harnesses", "ready,nope"])
        self.assertEqual(2, code)
        self.assertIn("unknown harness: nope (known: ready, no-scenario, not-installed)", err.getvalue())


if __name__ == "__main__":
    unittest.main()
