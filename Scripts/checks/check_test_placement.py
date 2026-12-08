#!/usr/bin/env python3
"""Test placement check, and the check that a test does not poll on its own.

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
directory does not count: a file that only holds an input or an output does
not make a test an integration test. Neither can a flat file that assembles
several production types be seen from its text; review catches those
(docs/architecture/testing.md "Placing a test").

A wait on a condition goes through `eventuallyHolds`, the shared helper that
fails the test at the line that waits when the condition never holds
(docs/architecture/testing.md "Writing a test"). So a test file that polls on
its own is reported too: a `while` or `repeat` loop, or a `for` loop bounded
by a count, with a sleep in its body, is named at its line, in every folder of
the two test roots, Support and Integration/ included. A loop that sleeps
without waiting on a condition says what it is in a comment right above it:

    // wait-exempt: a quiet period: nothing has arrived for `quietMilliseconds`.

That is a reader, which returns what arrived and leaves the outcome to the
caller; a wait for a quiet period; or a loop that paces work. A marker without
a reason is reported as well. A file that calls `eventuallyHolds` imports
Testing: the helper reads the waiting line with `#_sourceLocation`, a macro of
that module, and the build fails at the call without it (`no macro named
'_sourceLocation'`). `EventuallyHolds.swift` holds the one loop a test may
have.

Feature folders listed in ENFORCED are held to the placement rule, and they and
the shared doubles in WAIT_ENFORCED to the wait rule: a finding in one of them
fails the check, and run_tests.sh runs it before the suites. Every other folder
is reported, so a folder can be migrated before it is held to a rule. With
--report nothing of that fails. --list names each file instead of one line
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

# Folders held to the rules (repo-relative, with the trailing slash); add one once its report is clean.
ENFORCED: tuple[str, ...] = (
    "Tests/SlashVibeLogicTests/App/AgentMonitor/",
    "Tests/SlashVibeTests/AgentMonitor/",
    "Tests/SlashVibeLogicTests/Device/",
    "Tests/SlashVibeLogicTests/DeviceAudio/",
    "Tests/SlashVibeLogicTests/DevicePlugins/",
    "Tests/SlashVibeTests/Device/",
)
# Held to the wait rule as well: the shared doubles, which both targets compile.
WAIT_ENFORCED: tuple[str, ...] = ENFORCED + ("Tests/SlashVibeTests/Support/",)

# (reason, pattern). A call is matched only when it is the Darwin or Foundation call itself, not a method of the same
# name on one of our types, and never a word inside a string of faked output. A bare Darwin name is also the name a
# double may declare (`func connect() { connected = true }`), so a declaration is left out too.
DARWIN_CALL = r"(?<![\w.])(?<!func )"
INTEGRATION_ONLY: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("a socket", re.compile(
        rf"\bAF_UNIX\b|\bsockaddr_un\b|{DARWIN_CALL}socket\s*\(|{DARWIN_CALL}listen\s*\(|{DARWIN_CALL}connect\s*\(")),
    ("a process", re.compile(
        rf"(?<![\w.])Process\s*\(\s*\)|posix_spawn|\bNSWorkspace\.shared\b|\bNSRunningApplication\b"
        rf"|proc_pidinfo|proc_pidpath|\bsysctl\b|{DARWIN_CALL}popen\s*\(")),
    ("OS event delivery", re.compile(
        r"\bFSEventStreamCreate\s*\(|\bDispatchSource\.make\w*")),
)
SLEEP = re.compile(r"\bTask\s*(\([^)]*\))?\s*\.sleep\b|\bThread\.sleep\b|\busleep\s*\(")
# `import SlashVibeApp`, never `import SlashVibeApplication`.
APP_MODULE_IMPORT = re.compile(r"^\s*(?:@testable\s+)?import\s+SlashVibeApp\s*$", re.MULTILINE)
ASSERTION = re.compile(r"#expect\b|#require\b|\bIssue\.record\(|\bXCTAssert")

# A loop that can poll: `while`, `repeat`, or `for` over a count. A `for await` loop and one over a collection pace their elements.
LOOP_HEAD = re.compile(r"^(?:while\b|repeat\b|for\s+\w+\s+in\b)")
POLLING_LOOP = re.compile(r"^(?:while\b|repeat\b|for\s+\w+\s+in\s+0\.\.<)[^{]*\{")
# The comment right above a loop that sleeps without waiting on a condition; its reason says what the loop is.
WAIT_EXEMPT = re.compile(r"^//\s*wait-exempt:\s*(\S.*)$")
# The one polling loop a test may have: the shared wait every other wait goes through.
SHARED_WAIT = "Tests/SlashVibeTests/Support/EventuallyHolds.swift"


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
    carries the sleep on its own line waits on its condition, as does a loop written on one line."""
    for index, (indent, line) in enumerate(lines):
        match = SLEEP.search(line)
        if not match or LOOP_HEAD.match(line.lstrip()):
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


def polling_loops_in(path: Path) -> list[tuple[int, str]]:
    """(line, reason) of every loop that sleeps and does not say what it is right above its header. The header is a
    `while`, `repeat` or count-bounded `for` line, and runs on to the line that opens the body. The body is what follows
    the brace on that line when the line closes it, and else the lines that stay indented deeper than the header."""
    raw = path.read_text(encoding="utf-8", errors="replace").splitlines()
    code = [(number, len(line) - len(line.lstrip()), line.strip())
            for number, line in enumerate(raw) if line.strip() and not line.strip().startswith("//")]
    found = []
    for position, (number, indent, text) in enumerate(code):
        if not LOOP_HEAD.match(text):
            continue
        opening = position
        while "{" not in code[opening][2] and opening + 1 < len(code) and opening - position < 4:
            opening += 1
        brace = code[opening][2].find("{")
        if brace < 0 or not POLLING_LOOP.match(" ".join(line for _, _, line in code[position:opening + 1])):
            continue
        after = code[opening][2][brace + 1:]
        body = [after]
        if not after.rstrip().endswith("}"):
            for _, line_indent, line in code[opening + 1:]:
                if line_indent <= indent:
                    break
                body.append(line)
        if not any(SLEEP.search(line) for line in body):
            continue
        above = next((raw[index].strip() for index in range(number - 1, -1, -1) if raw[index].strip()), "")
        if WAIT_EXEMPT.match(above):
            continue
        found.append((number + 1, "a wait-exempt marker without a reason" if "wait-exempt:" in above
                      else "a polling loop of its own"))
    return found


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

    # feature folder -> {file: (line, reason)}
    polling: dict[str, dict[str, list[tuple[int, str]]]] = {}
    for path in sorted(TESTS.rglob("*.swift")):
        rel = path.relative_to(ROOT).as_posix()
        if not rel.startswith(TEST_ROOTS) or rel == SHARED_WAIT:
            continue
        loops = polling_loops_in(path)
        if loops:
            polling.setdefault(rel.rsplit("/", 1)[0], {})[rel] = loops

    total = sum(len(files) for files in polling.values())
    print(f"test waits: {total} test files poll on their own instead of waiting through eventuallyHolds")
    for folder in sorted(polling):
        print(f"{folder:<72}{len(polling[folder]):>5} file(s)")
        if list_files:
            for rel, loops in polling[folder].items():
                print(f"    {rel.rsplit('/', 1)[1]}: " + "; ".join(f"line {line}: {reason}" for line, reason in loops))
    if not list_files and total:
        print("    run with --list to see each file (docs/architecture/testing.md \"Writing a test\")")

    # This one breaks the hostless link instead of misplacing a test, so --report does not soften it.
    for rel in support_files_needing_the_app_module(TESTS / "SlashVibeTests" / "Support"):
        print(f"test support violation: Tests/SlashVibeTests/Support/{rel} imports SlashVibeApp, which the hostless target "
              "does not link; move it next to the hosted tests that use it", file=sys.stderr)
    if support_files_needing_the_app_module(TESTS / "SlashVibeTests" / "Support"):
        return 1

    failures = [f"test placement violation: {rel} is a flat (unit-layer) test file and uses {', '.join(reasons)}"
                for folder, files in per_folder.items() if f"{folder}/".startswith(ENFORCED)
                for rel, reasons in files.items()]
    failures += [f"test wait violation: {rel} carries {reason} at line {line}; wait on the condition through "
                 f"eventuallyHolds, or say what the loop is right above it (\"// wait-exempt: <what it is>\")"
                 for folder, files in polling.items() if f"{folder}/".startswith(WAIT_ENFORCED)
                 for rel, loops in files.items() for line, reason in loops[:1]]
    if failures and not report_only:
        for failure in failures:
            print(failure, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
