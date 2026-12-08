#!/usr/bin/env python3
"""End-to-end test runner, one harness per way an agent runs.

What runs for real: the packaged app (dist/SlashVibe.app) and the selected harnesses' agent programs, through the hooks
the app installs into each agent's settings. What is replaced: the model backend (a scripted mock on 127.0.0.1), the
user's home (a sandbox under /tmp), and the app's preferences (an isolated domain).

Usage: ./Scripts/testing/run_e2e.sh [--harnesses claude-cli,claude-desktop,...] [--list] [--keep] [--verbose]
The last line is the verdict: `RESULT: PASS`, `RESULT: FAIL`, or `RESULT: INCOMPLETE`.
Exit status: 0 PASS; 1 FAIL; 2 INCOMPLETE, an unknown harness, or the app itself cannot run.
"""

from __future__ import annotations

import argparse
import dataclasses
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Callable

E2E_ROOT = pathlib.Path(__file__).resolve().parent
if str(E2E_ROOT) not in sys.path:
    sys.path.insert(0, str(E2E_ROOT))

from harness.app import (  # noqa: E402
    APP,
    BUILD_COMMAND,
    DEBUG_INPUT_KEY,
    DEBUG_PREFERENCES_KEY,
    EXECUTABLE,
    FIRMWARE_LIBRARY,
    MOVE_DOWN,
    OPEN_SESSION,
    PREFERENCES_DOMAIN,
    TICK,
    AppLog,
    blocking_relay_running,
    child_environment,
    discard_preferences,
    missing_app_prerequisites,
    seed_preferences,
    wait_until,
)
from harness.claude_cli import AgentProcess, start_claude_cli  # noqa: E402
from scenarios.loader import ScenarioCase, load_scenarios_by_harness  # noqa: E402

SCENARIOS_ROOT = E2E_ROOT / "scenarios"
SCENARIOS_BY_HARNESS = load_scenarios_by_harness(SCENARIOS_ROOT)
PROGRAM_PATHS = (pathlib.Path("/Applications"), pathlib.Path.home() / "Applications")


@dataclasses.dataclass(frozen=True)
class Program:
    """Where a harness's agent program is on this machine: a command on PATH, or an app bundle."""

    label: str
    find: Callable[[], str | None]
    version: Callable[[str], str]

    def describe(self) -> str:
        found = self.find()
        if found is None:
            return f"{self.label} is not installed"
        return f"{self.label} {self.version(found)}"


def on_path(command: str) -> Program:
    def version(found: str) -> str:
        output = subprocess.run([found, "--version"], capture_output=True, text=True, timeout=20).stdout.strip()
        return output.splitlines()[0] if output else "(version unknown)"

    return Program(f"the {command} CLI", lambda: shutil.which(command), version)


def app_bundle(name: str) -> Program:
    def version(found: str) -> str:
        info = plistlib.loads((pathlib.Path(found) / "Contents" / "Info.plist").read_bytes())
        return str(info.get("CFBundleShortVersionString") or "(version unknown)")

    def find() -> str | None:
        return next((str(path / f"{name}.app") for path in PROGRAM_PATHS if (path / f"{name}.app").is_dir()), None)

    return Program(f"{name}.app", find, version)


@dataclasses.dataclass(frozen=True)
class AgentHarness:
    """One harness: one agent program, what its end-to-end run puts together, and what it needs to run."""

    name: str
    agent: str
    program: Program
    setup: str
    scenario: str | None
    why_no_scenario: str = ""
    hooks: tuple[str, str] = ("", "")
    transcripts: str = ""
    start: Callable[[pathlib.Path, ScenarioCase], tuple[object, AgentProcess]] | None = None
    cases: tuple[ScenarioCase, ...] = ()

    def why_it_cannot_run(self) -> str | None:
        """None when the harness can run; otherwise the reason, for the plan."""
        if self.start is None:
            return self.why_no_scenario
        if self.program.find() is None:
            return f"it drives {self.program.label}, which is not installed"
        return None


def _claude_cli_cases() -> tuple[ScenarioCase, ...]:
    return tuple(SCENARIOS_BY_HARNESS.get("claude-cli", ()))


def _start_claude_case(sandbox: pathlib.Path, case: ScenarioCase) -> tuple[object, AgentProcess]:
    return start_claude_cli(sandbox, prompt=case.prompt, turns=case.turns)


_CLAUDE_CASES = _claude_cli_cases()

HARNESSES: dict[str, AgentHarness] = {
    "claude-cli": AgentHarness(
        name="claude-cli", agent="claude", program=on_path("claude"),
        setup="the claude CLI, interactive in a pseudo-terminal, against the mock Anthropic Messages service",
        scenario=_CLAUDE_CASES[0].summary if _CLAUDE_CASES else None,
        why_no_scenario="no scenario JSON found under Tests/E2E/scenarios/",
        hooks=(".claude/settings.json", "slashvibe-claude-managed"),
        transcripts=".claude/projects/**/*.jsonl",
        start=_start_claude_case if _CLAUDE_CASES else None,
        cases=_CLAUDE_CASES),
    "claude-desktop": AgentHarness(
        name="claude-desktop", agent="claude", program=app_bundle("Claude"),
        setup="the Claude desktop app, with the Claude Code it embeds",
        scenario=None,
        why_no_scenario="no scenario yet: not probed whether the Claude Code embedded in Claude.app honors "
                        "ANTHROPIC_BASE_URL, which decides whether the mock can stand in for its model"),
    "codex-cli": AgentHarness(
        name="codex-cli", agent="codex", program=on_path("codex"),
        setup="the codex CLI", scenario=None, why_no_scenario="no scenario is written for it yet"),
    "codex-desktop": AgentHarness(
        name="codex-desktop", agent="codex", program=app_bundle("ChatGPT"),
        setup="the ChatGPT desktop app", scenario=None,
        why_no_scenario="no scenario: its IPC lane is the ChatGPT.app main process, which a mock cannot stand in for "
                        "(docs/modules/AgentMonitoring/end-to-end-testing.md)"),
    "opencode": AgentHarness(
        name="opencode", agent="opencode", program=on_path("opencode"),
        setup="the opencode CLI", scenario=None, why_no_scenario="no scenario is written for it yet"),
}


def transcript_holds_answer(sandbox: pathlib.Path, harness: AgentHarness, expected: str) -> pathlib.Path | None:
    """The agent's transcript file that records the answer as a tool result."""
    for path in sorted(sandbox.glob(harness.transcripts)):
        for line in path.read_text(errors="replace").splitlines():
            if '"tool_result"' in line and expected in line:
                return path
    return None


class Run:
    """One scenario case's run, from its sandbox to its verdict."""

    def __init__(self, harness: AgentHarness, case: ScenarioCase, keep: bool, verbose: bool) -> None:
        self.harness = harness
        self.case = case
        self.keep = keep
        self.verbose = verbose
        self.failures: list[str] = []
        self.sandbox: pathlib.Path | None = None
        self.app_log: AppLog | None = None
        self.agent: AgentProcess | None = None
        self.mock: object | None = None

    def passed(self, what: str) -> None:
        print(f"  ok   {what}", flush=True)

    def failed(self, what: str, evidence: list[str]) -> None:
        print(f"  FAIL {what}", flush=True)
        for line in evidence[:20]:
            print(f"       {line[:400]}", flush=True)
        self.failures.append(what)

    def press(self, app: subprocess.Popen, key: str, settle: float = 0.25) -> None:
        assert app.stdin is not None
        app.stdin.write((key + "\n").encode())
        app.stdin.flush()
        time.sleep(settle)

    def exercise(self, app: subprocess.Popen) -> None:
        assert self.sandbox is not None and self.app_log is not None and self.harness.start is not None
        sandbox, log, harness = self.sandbox, self.app_log, self.harness
        hooks = sandbox / harness.hooks[0]

        activated = log.wait_for("runtime activation: on", timeout=30)
        if activated:
            self.passed("the app activates monitoring from the sandbox")
        else:
            self.failed("the app activates monitoring from the sandbox",
                        log.tail(15) + ["(no log line says 'runtime activation: on')"])

        installed = wait_until(lambda: hooks.is_file() and harness.hooks[1] in hooks.read_text(), 30)
        if installed:
            self.passed(f"the app installs its hooks for {harness.agent} into the sandbox")
        else:
            self.failed(f"the app installs its hooks for {harness.agent} into the sandbox", log.tail(15))

        took_over = log.wait_for("Device window simulator active", timeout=60)
        if took_over:
            self.passed("the simulated device takes over the device endpoint")
        else:
            self.failed("the simulated device takes over the device endpoint",
                        log.tail(40)
                        + ["A SlashVibe device that is ready takes the endpoint over from the simulated one: unplug it."])

        # The agent starts only now: its hooks must find the app's socket listening.
        mock, agent = harness.start(sandbox, self.case)
        self.agent, self.mock = agent, mock
        asking = wait_until(lambda: blocking_relay_running(sandbox), 60)
        if asking:
            self.passed("the agent asks, and its question waits for the device")
        else:
            self.failed("the agent asks, and its question waits for the device", [
                f"model requests so far: {len(mock.requests)}",
                "agent screen:", *agent.screen()[-600:].splitlines()[-12:]])

        # Joystick right is nothing to an empty list and opens the focused session's detail once the question is on it.
        opened = None
        for _ in range(20):
            self.press(app, OPEN_SESSION, settle=0.75)
            opened = log.wait_for("Screen navigation page=detail", timeout=0.01)
            if opened:
                break
        if opened:
            self.passed(f"the device opens the session: {opened}")
        else:
            self.failed("the device opens the session", log.tail(12, category="display"))

        # The detail page takes its content in for about a third of a second and drops keys meanwhile.
        time.sleep(1.0)
        for key in self.case.device_keys:
            self.press(app, key)

        submitted = log.wait_for("submitted Screen question response", timeout=10)
        if submitted:
            self.passed("the device's answer goes back to the agent")
        else:
            self.failed("the device's answer goes back to the agent", log.tail(12, category="display"))

        tool_results = mock.tool_results
        expected_tool_result = self.case.expect.tool_result_contains
        answered = wait_until(lambda: any(expected_tool_result in content for content in tool_results()), 30)
        if answered:
            self.passed(f"the agent reads the answer: {tool_results()[0][:160]}")
        else:
            self.failed("the agent reads the answer", [
                f"model requests: {len(mock.requests)}", f"tool results: {tool_results()}"])

        # The agent's turn ends with the Stop hook; let it finish before its transcript is read.
        time.sleep(2.0)
        transcript = transcript_holds_answer(sandbox, harness, self.case.expect.transcript_contains)
        if transcript:
            self.passed(f"the agent's transcript holds the answer: {transcript.relative_to(sandbox)}")
        else:
            self.failed("the agent's transcript holds the answer",
                        [str(path.relative_to(sandbox)) for path in sorted(sandbox.glob(harness.transcripts))]
                        or ["no transcript file"])

    def go(self) -> bool:
        harness = self.harness
        assert harness.start is not None
        # Short on purpose: the app's hook socket lives under the home, and a Unix socket path is limited to 104 bytes.
        sandbox = pathlib.Path(tempfile.mkdtemp(prefix="sv-e2e-", dir="/tmp")).resolve()
        self.sandbox = sandbox
        (sandbox / ".claude").mkdir()
        (sandbox / "work").mkdir()
        seed_preferences(sandbox, harness.agent)
        mock: object | None = None
        app = None
        app_output = open(sandbox / "app-output.log", "w")
        try:
            app = subprocess.Popen(
                # Window state is not restored: it would come from the user's real preferences.
                [str(EXECUTABLE), "-ApplePersistenceIgnoreState", "YES"],
                stdin=subprocess.PIPE, stdout=app_output, stderr=subprocess.STDOUT,
                env=child_environment(sandbox, {DEBUG_INPUT_KEY: "stdin", DEBUG_PREFERENCES_KEY: PREFERENCES_DOMAIN}),
                cwd=str(sandbox / "work"))
            self.app_log = AppLog(app.pid)
            self.exercise(app)
            mock = self.mock
            if self.verbose:
                for line in self.app_log.tail(60):
                    print(f"       {line[:300]}", flush=True)
            return not self.failures
        finally:
            if self.agent is not None:
                self.agent.stop()
            if app is not None:
                app.terminate()
                try:
                    app.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    app.kill()
                    app.wait(timeout=8)
            discard_preferences()
            if self.app_log:
                self.app_log.dump(sandbox / "app-log.log")
                self.app_log.stop()
            if mock is not None:
                mock.stop()
            app_output.close()
            if self.failures:
                report = [f"sandbox kept at {sandbox}"]
                report += [f"  {line}" for line in (sandbox / "app-output.log").read_text(errors="replace").splitlines()[-10:]]
                if self.agent is not None:
                    report += ["  agent screen:", *[f"  {line}" for line in self.agent.screen()[-500:].splitlines()[-8:]]]
                print("\n".join(report), flush=True)
            elif not self.keep:
                shutil.rmtree(sandbox, ignore_errors=True)
            else:
                print(f"sandbox kept at {sandbox}", flush=True)


def selected_harnesses(requested: list[str] | None) -> list[AgentHarness]:
    """The harnesses asked for, or — when none was — every harness that has a scenario."""
    if requested:
        return [HARNESSES[name] for name in requested]
    return [harness for harness in HARNESSES.values() if harness.start is not None]


def print_plan(selected: list[AgentHarness], requested: bool) -> tuple[list[AgentHarness], list[tuple[AgentHarness, str]]]:
    """Say what will run and what will not, before anything does."""
    running: list[AgentHarness] = []
    held: list[tuple[AgentHarness, str]] = []
    for harness in selected:
        reason = harness.why_it_cannot_run()
        if reason:
            held.append((harness, reason))
        else:
            running.append(harness)
    names = ", ".join(selected and [harness.name for harness in selected]) or "none"
    print(f"end-to-end run — harnesses {'requested' if requested else 'with a scenario'}: {names}", flush=True)
    print("harnesses that will run:", flush=True)
    for harness in running:
        print(f"  {harness.name} ({harness.agent})", flush=True)
        print(f"    drives: {harness.program.describe()}", flush=True)
        print(f"    for real: {harness.setup}; the packaged Debug app (dist/SlashVibe.app); the hooks the app installs", flush=True)
        print("    replaced: the model backend (a mock on 127.0.0.1); the user's home (a sandbox under /tmp); "
              "the app's preferences (a domain of the run's own)", flush=True)
        print(f"    scenario: {harness.scenario}", flush=True)
    if not running:
        print("  none", flush=True)
    print("harnesses that will not run:", flush=True)
    for harness, reason in held:
        tail = "" if requested else " — not asked for, so skipped"
        print(f"  {harness.name} ({harness.agent}): {reason}; on this machine: {harness.program.describe()}{tail}", flush=True)
    unselected = [f"{harness.name} ({harness.agent})" for harness in HARNESSES.values() if harness not in selected]
    if unselected:
        print(f"  {', '.join(unselected)}: not selected (--harnesses names the harnesses to test)", flush=True)
    if not held and not unselected:
        print("  none", flush=True)
    return running, held


def verdict(failed: list[str], held: list[tuple[AgentHarness, str]]) -> str:
    """`PASS` when every harness that was asked for ran and passed; `FAIL` when one that ran failed; `INCOMPLETE` when nothing
    failed but an asked-for harness could not run."""
    if failed:
        return "FAIL"
    return "INCOMPLETE" if held else "PASS"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="End-to-end run of Agent Monitor, one harness per way an agent runs.")
    parser.add_argument("--harnesses", default="",
                        help="the harnesses to test, comma-separated (known: " + ", ".join(HARNESSES) + "); "
                             "default: every harness that has a scenario")
    parser.add_argument("--list", action="store_true", help="print the plan and exit")
    parser.add_argument("--keep", action="store_true", help="keep each sandbox home after a passing run")
    parser.add_argument("--verbose", action="store_true", help="print the app's log lines after each harness")
    args = parser.parse_args(argv)

    requested = [name.strip() for name in args.harnesses.split(",") if name.strip()] or None
    unknown = [name for name in (requested or []) if name not in HARNESSES]
    if unknown:
        print(f"unknown harness: {', '.join(unknown)} (known: {', '.join(HARNESSES)})", file=sys.stderr)
        return 2

    missing = missing_app_prerequisites()
    if missing and not args.list:
        print("the end-to-end run cannot start — the app side is not ready:", file=sys.stderr)
        for item in missing:
            print(f"  - {item}", file=sys.stderr)
        return 2

    selected = selected_harnesses(requested)
    running, held = print_plan(selected, requested is not None)
    if missing:
        print("the app side is not ready, so nothing can run:", flush=True)
        for item in missing:
            print(f"  - {item}", flush=True)
    if args.list:
        return 0

    failed: list[str] = []
    started_all = time.monotonic()
    if not running:
        print("nothing to run.", flush=True)
    for harness in running:
        print(f"\n[{harness.name}]", flush=True)
        started = time.monotonic()
        passed = all(Run(harness, case, args.keep, args.verbose).go() for case in harness.cases)
        print(f"RESULT {harness.name}: {'PASS' if passed else 'FAIL'} ({time.monotonic() - started:.1f}s)", flush=True)
        if not passed:
            failed.append(harness.name)

    for harness, reason in held:
        print(f"asked for, not run: {harness.name} — {reason}", flush=True)
    unmet = f"; {len(held)} asked-for harness{'es' if len(held) != 1 else ''} did not run" if held else ""
    print(f"\nRESULT: {verdict(failed, held)} ({len(running)} harness{'es' if len(running) != 1 else ''} run, "
          f"{time.monotonic() - started_all:.1f}s){unmet}", flush=True)
    if failed:
        return 1
    return 2 if held else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
