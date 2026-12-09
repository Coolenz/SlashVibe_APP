"""Packaged SlashVibe.app harness: prerequisites, sandbox preferences, debug input and unified log."""

from __future__ import annotations

import json
import os
import pathlib
import plistlib
import subprocess
import threading
import time

REPO = pathlib.Path(__file__).resolve().parents[3]
APP = REPO / "dist" / "SlashVibe.app"
EXECUTABLE = APP / "Contents" / "MacOS" / "SlashVibeApp"
FIRMWARE_LIBRARY = APP / "Contents" / "Frameworks" / "libSlashVibeFirmwareScreen.dylib"
BUILD_COMMAND = "SIGNING_IDENTITY=- ./Scripts/build/build_app.sh --local-signing --firmware-screen"
PREFERENCES_DOMAIN = "com.slashvibe.desktop.e2e"
DEBUG_INPUT_KEY = "SLASHVIBE_DEBUG_DEVICE_INPUT"
DEBUG_PREFERENCES_KEY = "SLASHVIBE_DEBUG_PREFERENCES_DOMAIN"

# Simulated device debug keys (`ScreenInputEventKind` names).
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
    """Seed an isolated preference domain: onboarding complete, agent consented, simulated device on, no account."""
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
    """Remove the run's preference domain and its plist file."""
    subprocess.run(["defaults", "delete", PREFERENCES_DOMAIN], capture_output=True)
    time.sleep(0.5)
    # `defaults delete` empties the domain and leaves the file; with no process left that holds the domain, the file stays gone.
    pathlib.Path.home().joinpath("Library", "Preferences", f"{PREFERENCES_DOMAIN}.plist").unlink(missing_ok=True)


def wait_until(condition, timeout: float) -> bool:
    deadline = time.monotonic() + timeout
    while not condition():
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.1)
    return True


def blocking_relay_count(sandbox: pathlib.Path) -> int:
    """Count of live blocking hook relay processes for this sandbox."""
    commands = subprocess.run(["ps", "-axo", "command="], capture_output=True, text=True).stdout
    names = (str(sandbox), f"/tmp/{sandbox.name}")
    return sum(
        1 for line in commands.splitlines()
        if "hook-relay" in line and "--blocking" in line and any(name in line for name in names)
    )


def blocking_relay_running(sandbox: pathlib.Path) -> bool:
    """True while at least one blocking hook relay for this sandbox is alive."""
    return blocking_relay_count(sandbox) > 0


class AppLog:
    """The app's unified-log lines as they arrive, kept as (category, message)."""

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

    def cursor(self) -> int:
        with self._lock:
            return len(self.lines)

    def wait_for(self, needle: str, timeout: float, start_index: int = 0) -> str | None:
        """The first line at or after `start_index` that holds `needle`, or None when none came in time."""
        deadline = time.monotonic() + timeout
        while True:
            with self._lock:
                hits = [message for _, message in self.lines[start_index:] if needle in message]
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
        """Write every captured line to `path` for failure diagnosis."""
        with self._lock:
            lines = list(self.lines)
        path.write_text("".join(f"[{where}] {message}\n" for where, message in lines))

    def stop(self) -> None:
        self._process.terminate()
        self._process.wait(timeout=5)
