#!/usr/bin/env python3
"""End-to-end run of Agent Monitor, one harness per way an agent runs.

A harness is one agent program on this machine: the claude CLI and the Claude desktop app are two, because the app embeds its
own Claude Code and reads and writes differently (docs/modules/AgentMonitoring/end-to-end-testing.md, "Desktop agents").
What runs for real: the packaged app (dist/SlashVibe.app) and the selected harnesses' agent programs, through the hooks the
app installs into each agent's settings. What is replaced: the model backend (a mock on 127.0.0.1), the user's home — a sandbox under
/tmp serves the app and the agent — and the app's preferences, which get a domain of their own for the run. A run leaves the
user's agent configuration, sessions and app settings untouched.

The harnesses are chosen at start (`--harnesses claude-cli,claude-desktop`; without it, every harness that has a scenario),
and the plan is printed before anything runs: which harnesses will run and what each puts together, and which will not, with
the reason. A harness that was not asked for is skipped when it cannot run; one that was asked for is reported.

How a run drives (docs/modules/AgentMonitoring/end-to-end-testing.md):

  - The app is launched from its bundle with the sandbox as its home. Every file follows it; the app's preferences do
    not follow a home directory on macOS, so the run gives them a domain of its own
    (`SLASHVIBE_DEBUG_PREFERENCES_DOMAIN`, read by Debug builds), seeds it — onboarding complete, the agent's integration
    consented, the simulated device window on, no account — and deletes it afterwards. Monitoring then starts with no one
    at the keyboard.
  - The keys go in through the app's debug input channel (`SLASHVIBE_DEBUG_DEVICE_INPUT=stdin`): the device's debug keys,
    one a line. Nothing takes the keyboard focus.
  - `AskUserQuestion` exists only in the claude CLI's interactive mode (`-p` offers no such tool), so that CLI runs in a
    pseudo-terminal, with its first-run dialogs answered in advance inside the sandbox.

Usage: ./Scripts/testing/e2e/run_e2e.py [--harnesses claude-cli,claude-desktop,...] [--list] [--keep] [--verbose]
The last line is the verdict: `RESULT: PASS` every harness that was asked for ran and passed; `RESULT: FAIL` one that ran
failed; `RESULT: INCOMPLETE` nothing failed, but an asked-for harness could not run.
Exit status: 0 PASS; 1 FAIL; 2 INCOMPLETE, an unknown harness, or the app itself cannot run.
"""

from __future__ import annotations

import argparse
import dataclasses
import fcntl
import json
import os
import pathlib
import plistlib
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
from typing import Callable

import mock_anthropic

REPO = pathlib.Path(__file__).resolve().parents[3]
APP = REPO / "dist" / "SlashVibe.app"
EXECUTABLE = APP / "Contents" / "MacOS" / "SlashVibeApp"
FIRMWARE_LIBRARY = APP / "Contents" / "Frameworks" / "libSlashVibeFirmwareScreen.dylib"
BUILD_COMMAND = "SIGNING_IDENTITY=- ./Scripts/build/build_app.sh --local-signing --firmware-screen"
PREFERENCES_DOMAIN = "com.slashvibe.desktop.e2e"
DEBUG_INPUT_KEY = "SLASHVIBE_DEBUG_DEVICE_INPUT"
DEBUG_PREFERENCES_KEY = "SLASHVIBE_DEBUG_PREFERENCES_DOMAIN"
ANSWER = "Beta"

# The firmware's gesture for a choice (the same one the integration scenario presses): joystick right opens the focused
# session, joystick down moves off the question to an option, Return ticks it, and joystick right submits the ticked option.
OPEN_SESSION, MOVE_DOWN, TICK = "switchBoardNext", "rotateNext", "pressPrimary"


def missing_app_prerequisites() -> list[str]:
    """What every harness needs and the machine does not have, each with the way to provide it."""
    missing = []
    if not EXECUTABLE.is_file():
        missing.append(f"{EXECUTABLE.relative_to(REPO)} is not built.\n       build it: {BUILD_COMMAND}")
    else:
        if not FIRMWARE_LIBRARY.is_file():
            missing.append("the app carries no firmware rendering library, so the simulated device has no screen.\n"
                           f"       rebuild it: {BUILD_COMMAND}")
        if DEBUG_INPUT_KEY.encode() not in EXECUTABLE.read_bytes():
            missing.append("the app has no debug input channel: it is a Release build.\n"
                           f"       rebuild it as Debug: {BUILD_COMMAND}")
    session = subprocess.run(["launchctl", "managername"], capture_output=True, text=True).stdout.strip()
    if session != "Aqua":
        missing.append(f"there is no GUI session here (launchctl managername: {session or 'none'}); "
                       "the simulated device window needs one to be shown.")
    return missing


def child_environment(sandbox: pathlib.Path, extra: dict[str, str]) -> dict[str, str]:
    """The shell's environment minus what this harness or the user's agents set, with the sandbox as the home."""
    environment = {key: value for key, value in os.environ.items()
                   if not key.startswith(("SLASHVIBE_", "ANTHROPIC_", "CLAUDE_"))}
    environment.update({"HOME": str(sandbox), "CFFIXED_USER_HOME": str(sandbox)})
    environment.update(extra)
    return environment


def seed_preferences(sandbox: pathlib.Path, agent: str) -> None:
    """The app's preferences for the run, in a domain of the run's own: a user who finished onboarding, consented to the
    agent's integration, turned the simulated device on, and has no account. Whatever an earlier run left goes first."""
    discard_preferences()
    seed = sandbox / "preferences.plist"
    seed.write_bytes(plistlib.dumps({
        "onboarding.completed": True,
        "onboarding.accessibilityPrompted": True,
        "developer.mode": True,
        "deviceWindow.enabled": True,
        "agentIntegration.enabledProviders": [agent],
    }))
    subprocess.run(["defaults", "import", PREFERENCES_DOMAIN, str(seed)], check=True)


def discard_preferences() -> None:
    """The run's preference domain and its file, gone. A crash may leave them behind; the next run removes them here."""
    subprocess.run(["defaults", "delete", PREFERENCES_DOMAIN], capture_output=True)
    time.sleep(0.5)
    # `defaults delete` empties the domain and leaves the file; with no process left that holds the domain, the file stays gone.
    pathlib.Path.home().joinpath("Library", "Preferences", f"{PREFERENCES_DOMAIN}.plist").unlink(missing_ok=True)


class AppLog:
    """The app's unified-log lines as they arrive, kept as (category, message).

    At debug level: what the driver waits for is logged at info, but the device's snapshot applies come at debug
    (`device applied display snapshot sequence=N`), and the dump of a failing run is the record to read.
    """

    def __init__(self, pid: int) -> None:
        self.lines: list[tuple[str, str]] = []
        self._lock = threading.Lock()
        self._process = subprocess.Popen(
            ["log", "stream", "--level", "debug", "--style", "ndjson", "--process", str(pid)],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self) -> None:
        assert self._process.stdout is not None
        for line in self._process.stdout:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            message = entry.get("eventMessage") or ""
            category = entry.get("categoryID") or entry.get("category") or ""
            with self._lock:
                self.lines.append((category, message))

    def wait_for(self, needle: str, timeout: float) -> str | None:
        """The first line that holds `needle`, or None when none came in time."""
        deadline = time.monotonic() + timeout
        while True:
            with self._lock:
                hits = [message for _, message in self.lines if needle in message]
            if hits:
                return hits[0]
            if time.monotonic() >= deadline:
                return None
            time.sleep(0.1)

    def tail(self, count: int, category: str | None = None) -> list[str]:
        with self._lock:
            lines = [f"[{where}] {message}" for where, message in self.lines if category is None or where == category]
        return lines[-count:]

    def dump(self, path: pathlib.Path) -> None:
        """Every line so far, one a line, for the report of a failing run."""
        with self._lock:
            lines = list(self.lines)
        path.write_text("".join(f"[{where}] {message}\n" for where, message in lines))

    def stop(self) -> None:
        self._process.terminate()
        self._process.wait(timeout=5)


# ── the agents ────────────────────────────────────────────────────────────────────────────────────────────────────────


class AgentProcess:
    """An agent CLI in a pseudo-terminal. Its screen is kept as plain text for the failure report."""

    def __init__(self, command: list[str], environment: dict[str, str], work: pathlib.Path) -> None:
        self._screen = bytearray()
        self._master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
        self._process = subprocess.Popen(
            command, stdin=slave, stdout=slave, stderr=slave,
            env=environment, cwd=str(work), start_new_session=True)
        os.close(slave)
        threading.Thread(target=self._drain, daemon=True).start()

    def _drain(self) -> None:
        while True:
            ready, _, _ = select.select([self._master], [], [], None)
            if not ready:
                continue
            try:
                chunk = os.read(self._master, 65536)
            except OSError:
                return
            if not chunk:
                return
            self._screen.extend(chunk)

    def screen(self) -> str:
        text = self._screen.decode("utf-8", "replace")
        text = re.sub(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)", "", text)
        return re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]|\x1b[()][A-Za-z0-9]|\x1b[=>78]", "", text)

    def stop(self) -> None:
        if self._process.poll() is None:
            os.killpg(self._process.pid, signal.SIGTERM)
            try:
                self._process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(self._process.pid, signal.SIGKILL)
                self._process.wait(timeout=5)
        os.close(self._master)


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


PROGRAM_PATHS = (pathlib.Path("/Applications"), pathlib.Path.home() / "Applications")


@dataclasses.dataclass(frozen=True)
class AgentHarness:
    """One harness: one agent program, what its end-to-end run puts together, and what it needs to run.

    `start` opens the agent's model backend and starts the agent in the sandbox; it exists only once there is a scenario.
    """
    name: str
    agent: str                                  # the agent whose integration the app is consented to (the app's provider name)
    program: Program
    setup: str
    scenario: str | None
    why_no_scenario: str = ""
    hooks: tuple[str, str] = ("", "")           # (the file the app installs its hooks into, the marker it writes there)
    transcripts: str = ""                       # where the agent writes its transcripts, under the sandbox
    start: Callable[[pathlib.Path], tuple[object, AgentProcess]] | None = None

    def why_it_cannot_run(self) -> str | None:
        """None when the harness can run; otherwise the reason, for the plan."""
        if self.start is None:
            return self.why_no_scenario
        if self.program.find() is None:
            return f"it drives {self.program.label}, which is not installed"
        return None


def start_claude_cli(sandbox: pathlib.Path) -> tuple[mock_anthropic.MockAnthropic, AgentProcess]:
    """The claude CLI against the mock Anthropic Messages service, with its first-run dialogs answered in advance."""
    work = sandbox / "work"
    mock = mock_anthropic.MockAnthropic().start()
    api_key = "sk-ant-e2e-probe"
    (sandbox / ".claude.json").write_text(json.dumps({
        "hasCompletedOnboarding": True,
        "theme": "dark",
        "customApiKeyResponses": {"approved": [api_key], "rejected": []},
        "projects": {str(work): {"allowedTools": [], "hasTrustDialogAccepted": True, "projectOnboardingSeenCount": 1}},
    }))
    process = AgentProcess(
        ["claude", "Ask me which option to pick, then tell me my choice."],
        child_environment(sandbox, {
            "ANTHROPIC_BASE_URL": mock.base_url,
            "ANTHROPIC_API_KEY": api_key,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "TERM": "xterm-256color",
        }),
        work)
    return mock, process


# Every way an agent runs on this machine. The desktop harnesses are listed although they have no scenario: the plan says
# what is on the machine, and a harness with a scenario is a line here plus a `start`.
HARNESSES: dict[str, AgentHarness] = {
    "claude-cli": AgentHarness(
        name="claude-cli", agent="claude", program=on_path("claude"),
        setup="the claude CLI, interactive in a pseudo-terminal, against the mock Anthropic Messages service",
        scenario="a choice question is answered on the device and the agent reads the answer",
        hooks=(".claude/settings.json", "slashvibe-claude-managed"),
        transcripts=".claude/projects/**/*.jsonl",
        start=start_claude_cli),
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


# ── one harness's run ──────────────────────────────────────────────────────────────────────────────────────────────────


def blocking_relay_running(sandbox: pathlib.Path) -> bool:
    """The relay of a blocking hook is alive: the agent is waiting for the device to answer."""
    commands = subprocess.run(["ps", "-axo", "command="], capture_output=True, text=True).stdout
    names = (str(sandbox), f"/tmp/{sandbox.name}")
    return any("hook-relay" in line and "--blocking" in line and any(name in line for name in names)
               for line in commands.splitlines())


def transcript_holds_answer(sandbox: pathlib.Path, harness: AgentHarness) -> pathlib.Path | None:
    """The agent's transcript file that records the answer as a tool result."""
    for path in sorted(sandbox.glob(harness.transcripts)):
        for line in path.read_text(errors="replace").splitlines():
            if '"tool_result"' in line and ANSWER in line:
                return path
    return None


class Run:
    """One harness's run, from its sandbox to its verdict."""

    def __init__(self, harness: AgentHarness, keep: bool, verbose: bool) -> None:
        self.harness = harness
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
        mock, agent = harness.start(sandbox)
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
        for key in (MOVE_DOWN, MOVE_DOWN, TICK, OPEN_SESSION):
            self.press(app, key)

        submitted = log.wait_for("submitted Screen question response", timeout=10)
        if submitted:
            self.passed("the device's answer goes back to the agent")
        else:
            self.failed("the device's answer goes back to the agent", log.tail(12, category="display"))

        tool_results = mock.tool_results
        answered = wait_until(lambda: any(ANSWER in content for content in tool_results()), 30)
        if answered:
            self.passed(f"the agent reads the answer: {tool_results()[0][:160]}")
        else:
            self.failed("the agent reads the answer", [
                f"model requests: {len(mock.requests)}", f"tool results: {tool_results()}"])

        # The agent's turn ends with the Stop hook; let it finish before its transcript is read.
        time.sleep(2.0)
        transcript = transcript_holds_answer(sandbox, harness)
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


def wait_until(condition, timeout: float) -> bool:
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.1)
    return True


# ── the plan ────────────────────────────────────────────────────────────────────────────────────────────────────────


def selected_harnesses(requested: list[str] | None) -> list[AgentHarness]:
    """The harnesses asked for, or — when none was — every harness that has a scenario."""
    if requested:
        return [HARNESSES[name] for name in requested]
    return [harness for harness in HARNESSES.values() if harness.start is not None]


def print_plan(selected: list[AgentHarness], requested: bool) -> tuple[list[AgentHarness], list[tuple[AgentHarness, str]]]:
    """Say what will run and what will not, before anything does.

    Returns the harnesses that will run, and (harness, reason) for the selected ones that will not.
    """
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
        passed = Run(harness, args.keep, args.verbose).go()
        print(f"RESULT {harness.name}: {'PASS' if passed else 'FAIL'} ({time.monotonic() - started:.1f}s)", flush=True)
        if not passed:
            failed.append(harness.name)

    for harness, reason in held:
        print(f"asked for, not run: {harness.name} — {reason}", flush=True)
    unmet = f"; {len(held)} asked-for harness{'es' if len(held) != 1 else ''} did not run" if held else ""
    # The verdict closes the run, so it is the line to read.
    print(f"\nRESULT: {verdict(failed, held)} ({len(running)} harness{'es' if len(running) != 1 else ''} run, "
          f"{time.monotonic() - started_all:.1f}s){unmet}", flush=True)
    if failed:
        return 1
    # A harness that was asked for and could not run is reported as such: the request was not met.
    return 2 if held else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
