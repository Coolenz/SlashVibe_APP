#!/usr/bin/env python3
"""Test placement check.

A test file is unit-layer when it sits flat in its feature folder, and
integration-layer when it sits in an `Integration/` folder under it
(docs/architecture/testing.md "Where tests and fixtures live"). A unit test
assembles one type and uses nothing a system we do not own produces, so a flat
file that does any of the following belongs in `Integration/`:

  - opens a socket
  - starts a child process, or queries processes and running apps
  - subscribes to OS event delivery (an FSEvents stream, a dispatch source)
  - asserts right after a fixed sleep: the outcome then rests on real time
    passing, a system we do not own. Wait on a condition instead; when the
    behavior under test is time itself, the file belongs in `Integration/`.

The check reads text only and keeps to what text can decide. A temporary
directory does not count: a file that only holds an input or an output does not
make a test an integration test. A sleep inside a polling loop does not count
either. Neither can a flat file that assembles several production types be seen
from its text; review catches those (docs/architecture/testing.md "Placing a test").

Feature folders listed in ENFORCED are held to the rule: a finding in one of
them fails the check, and run_tests.sh runs it before the suites. Every other
folder is reported, so a folder can be migrated before it is held to the rule.
With --report nothing of that fails. --list names each file instead of one line
per folder.

One rule holds whatever --report says: a file under Tests/SlashVibeTests/Support/
must not import SlashVibeApp. The hostless target compiles that folder too and does
not link the app module, so such a file fails its link; it belongs next to the
hosted tests that use it.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
TESTS = ROOT / "Tests"
TEST_ROOTS = ("Tests/SlashVibeLogicTests/", "Tests/SlashVibeTests/")
INTEGRATION_DIR = "/Integration/"
SUPPORT = "/Support/"

# Feature folders held to the rule (repo-relative, with the trailing slash); add one once its report is clean.
ENFORCED: tuple[str, ...] = (
    "Tests/SlashVibeLogicTests/App/AgentMonitor/",
    "Tests/SlashVibeTests/AgentMonitor/",
)

# (reason, pattern). A call is matched only when it is the Darwin or Foundation call itself, not a method of the same
# name on one of our types, and never a word inside a string of faked output.
INTEGRATION_ONLY: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("a socket", re.compile(
        r"\bAF_UNIX\b|\bsockaddr_un\b|(?<![\w.])socket\s*\(|(?<![\w.])listen\s*\(|(?<![\w.])connect\s*\(")),
    ("a process", re.compile(
        r"(?<![\w.])Process\s*\(\s*\)|posix_spawn|\bNSWorkspace\.shared\b|\bNSRunningApplication\b"
        r"|proc_pidinfo|proc_pidpath|\bsysctl\b|(?<![\w.])popen\s*\(")),
    ("OS event delivery", re.compile(
        r"\bFSEventStreamCreate\s*\(|\bDispatchSource\.make\w*")),
)
SLEEP = re.compile(r"\bTask\s*(\([^)]*\))?\s*\.sleep\b|\bThread\.sleep\b|\busleep\s*\(")
# `import SlashVibeApp`, never `import SlashVibeApplication`.
APP_MODULE_IMPORT = re.compile(r"^\s*(?:@testable\s+)?import\s+SlashVibeApp\s*$", re.MULTILINE)
ASSERTION = re.compile(r"#expect\b|#require\b|\bIssue\.record\(|\bXCTAssert")


def code_lines(path: Path) -> list[tuple[int, str]]:
    """(indentation, line) of every code line; a comment line is dropped, code is read as it stands."""
    lines = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith("//"):
            lines.append((len(line) - len(line.lstrip()), line))
    return lines


def asserts_after_a_fixed_sleep(lines: list[tuple[int, str]]) -> bool:
    """A sleep whose next statement, at the same indentation, is an assertion: the test waits for real time and then
    asserts. Inside a polling loop the next line closes the loop, at a lower indentation, and a loop header that
    carries the sleep on its own line waits on its condition."""
    for index, (indent, line) in enumerate(lines):
        match = SLEEP.search(line)
        if not match or line.lstrip().startswith(("while", "repeat")):
            continue
        if ASSERTION.search(line[match.end():]):
            return True
        if index + 1 < len(lines):
            next_indent, next_line = lines[index + 1]
            if next_indent == indent and ASSERTION.search(next_line):
                return True
    return False


def reasons_in(path: Path) -> list[str]:
    lines = code_lines(path)
    found = {reason for _, line in lines for reason, pattern in INTEGRATION_ONLY if pattern.search(line)}
    if asserts_after_a_fixed_sleep(lines):
        found.add("a fixed sleep before an assertion")
    return sorted(found)


def support_files_needing_the_app_module(support: Path) -> list[str]:
    """Files under `support` that import `SlashVibeApp`, as paths relative to it."""
    return [
        path.relative_to(support).as_posix()
        for path in sorted(support.rglob("*.swift"))
        if APP_MODULE_IMPORT.search(path.read_text(encoding="utf-8", errors="replace"))
    ]


def main(argv: list[str]) -> int:
    report_only = "--report" in argv
    list_files = "--list" in argv
    unknown = [a for a in argv if a not in {"--report", "--list"}]
    if unknown:
        print(f"unknown argument: {unknown[0]}", file=sys.stderr)
        return 2

    # feature folder -> {file: reasons}
    per_folder: dict[str, dict[str, list[str]]] = {}
    for path in sorted(TESTS.rglob("*.swift")):
        rel = path.relative_to(ROOT).as_posix()
        if SUPPORT in rel or INTEGRATION_DIR in rel or not rel.startswith(TEST_ROOTS):
            continue
        if "@Test" not in path.read_text(encoding="utf-8", errors="replace"):
            continue
        reasons = reasons_in(path)
        if reasons:
            per_folder.setdefault(rel.rsplit("/", 1)[0], {})[rel] = reasons

    total = sum(len(files) for files in per_folder.values())
    print(f"test placement: {total} flat test files use what only the integration layer may use")
    for folder in sorted(per_folder):
        print(f"{folder:<72}{len(per_folder[folder]):>5} file(s)")
        if list_files:
            for rel, reasons in per_folder[folder].items():
                print(f"    {rel.rsplit('/', 1)[1]}: {', '.join(reasons)}")
    if not list_files and total:
        print("    run with --list to see each file (docs/architecture/testing.md \"Placing a test\")")

    # This one breaks the hostless link instead of misplacing a test, so --report does not soften it.
    for rel in support_files_needing_the_app_module(TESTS / "SlashVibeTests" / "Support"):
        print(f"test support violation: Tests/SlashVibeTests/Support/{rel} imports SlashVibeApp, which the hostless target "
              "does not link; move it next to the hosted tests that use it", file=sys.stderr)
    if support_files_needing_the_app_module(TESTS / "SlashVibeTests" / "Support"):
        return 1

    violations = [(rel, reasons)
                  for folder, files in per_folder.items() if f"{folder}/".startswith(ENFORCED)
                  for rel, reasons in files.items()]
    if violations and not report_only:
        for rel, reasons in violations:
            print(f"test placement violation: {rel} is a flat (unit-layer) test file and uses {', '.join(reasons)}",
                  file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
