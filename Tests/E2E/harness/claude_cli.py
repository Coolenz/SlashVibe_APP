"""Claude CLI harness: interactive PTY process against a local MockAnthropic server."""

from __future__ import annotations

import fcntl
import json
import os
import pathlib
import pty
import re
import select
import signal
import struct
import subprocess
import termios
import threading
from typing import Sequence

from harness.app import child_environment
from harness.mock_anthropic import MockAnthropic
from harness.mock_llm import Turn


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

    def send(self, text: str) -> None:
        """Write raw bytes (such as terminal keys or Escape) to the agent's PTY."""
        os.write(self._master, text.encode("utf-8"))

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


def start_claude_cli(
    sandbox: pathlib.Path,
    prompt: str,
    turns: Sequence[Turn],
    permission_mode: str | None = None,
) -> tuple[MockAnthropic, AgentProcess]:
    """Start the `claude` CLI in a PTY against a scripted MockAnthropic server.

    `permission_mode` is the CLI's own `--permission-mode`. A scenario about approval names it: which requests reach
    the hooks depends on the mode, and the CLI's default has moved between versions.
    """
    work = sandbox / "work"
    mock = MockAnthropic(turns=turns, prompt=prompt).start()
    api_key = "sk-ant-e2e-probe"
    (sandbox / ".claude.json").write_text(json.dumps({
        "hasCompletedOnboarding": True,
        "theme": "dark",
        "customApiKeyResponses": {"approved": [api_key], "rejected": []},
        "projects": {str(work): {"allowedTools": [], "hasTrustDialogAccepted": True, "projectOnboardingSeenCount": 1}},
    }))
    process = AgentProcess(
        ["claude", *(["--permission-mode", permission_mode] if permission_mode else []), prompt],
        child_environment(sandbox, {
            "ANTHROPIC_BASE_URL": mock.base_url,
            "ANTHROPIC_API_KEY": api_key,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "TERM": "xterm-256color",
        }),
        work)
    return mock, process
