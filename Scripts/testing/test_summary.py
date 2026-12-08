#!/usr/bin/env python3
"""Print a compact summary of one xcodebuild test phase.

Usage: test_summary.py <path-to-.xcresult> [<raw-xcodebuild-log>] [--expect <test-identifier>]

Per-test results come from the raw log whenever it holds test lines. Swift
Testing prints one terminal line per test (✔ passed, ✘ failed, ➜ skipped with
its reason; older versions printed ⚠), and that line is always written. The result bundle is less reliable: on some
machines xctest fails to handle a failure event ("Failed to handle event" is
logged right before the ✘ line), the bundle then records the test as passed and
xcodebuild exits 0. The bundle still supplies the wall clock and the warning
count, and a disagreement between the two sources is printed.

--expect exits 3 unless an executed test corresponds to the identifier: a wrong
-only-testing: exits 0 and looks like a pass, and its bundle can still hold the
empty `.xctest` container.

Keeps agent context windows small after a quiet `xcodebuild test` run:
wall clock, counts, total test time, slowest tests, and failed identifiers.

Leaf tests at or above SLASHVIBE_TEST_SLOW_TEST_SECONDS (default 30, 0=off)
draw a stderr warning — unit tests are expected to stay fast; the slowest-N
list alone does not force anyone to look at it.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

# Console lines of Swift Testing, as xcodebuild prints them without -quiet.
# A test named `run` prints as `Test run()`, so "run with" is unambiguous.
PASS_LINE = re.compile(r"^✔ Test (?!run with )(.+?) passed after ([\d.]+) seconds\.$")
FAIL_LINE = re.compile(r"^✘ Test (?!run with )(.+?) failed after ([\d.]+) seconds with (\d+) issues?\.$")
ISSUE_LINE = re.compile(r"^✘ Test (?!run with )(.+?) recorded an issue at (\S+?): (.*)$")
SKIP_LINE = re.compile(r"^(?:⚠\ufe0e?|➜) Test (?!run with )(.+?) skipped(?::\s*(.*))?$")
SUITE_LINE = re.compile(r"^[◇✔✘] Suite (.+?) (?:started|passed|failed)\b")
RUN_LINE = re.compile(
    r"^[✔✘] Test run with (\d+) tests? in (\d+) suites? (passed|failed) after ([\d.]+) seconds"
    r"(?: with (\d+) issues?)?\.$")
# XCTest output, for a suite that still uses it.
XCTEST_LINE = re.compile(r"^Test Case '-\[([^]]+)\]' (passed|failed) \(([\d.]+) seconds\)\.$")
CASE_COUNT = re.compile(r" with \d+ tests? cases?$")


def xcresulttool(args, xcresult):
    out = subprocess.run(
        ["xcrun", "xcresulttool", "get", "--legacy", "--format", "json",
         "--path", str(xcresult)] + args,
        capture_output=True, text=True,
    )
    if out.returncode != 0 or not out.stdout.strip():
        return None
    try:
        return json.loads(out.stdout)
    except json.JSONDecodeError:
        return None


def val(x):
    return x.get("_value") if isinstance(x, dict) else None


def collect_leaf_tests(node, out):
    if not isinstance(node, dict):
        return
    has_children = False
    for key in ("tests", "subtests"):
        sub = node.get(key, {})
        vals = sub.get("_values") if isinstance(sub, dict) else sub
        if vals:
            has_children = True
            for v in vals:
                collect_leaf_tests(v, out)
    if not has_children and "duration" in node:
        out.append((
            float(val(node.get("duration")) or 0),
            val(node.get("testStatus")) or "?",
            val(node.get("identifier")) or val(node.get("name")) or "?",
        ))


def bundle_summary(xcresult):
    """Wall clock, warning count and per-test status from the bundle; None when it cannot be read."""
    if not xcresult.exists():
        return None
    inv = xcresulttool([], xcresult)
    if inv is None:
        return None
    actions = inv.get("actions", {}).get("_values", [])
    started = ended = None
    for a in actions:
        if started is None:
            started = val(a.get("startedTime"))
            ended = val(a.get("endedTime"))
    metrics = inv.get("metrics", {})
    tests_ref_id = None
    for a in actions:
        rid = a.get("actionResult", {}).get("testsRef", {}).get("id")
        if rid:
            tests_ref_id = val(rid)
            break
    tests = []
    if tests_ref_id:
        summ = xcresulttool(["--id", tests_ref_id], xcresult)
        if summ:
            for s in summ.get("summaries", {}).get("_values", []):
                for ts in s.get("testableSummaries", {}).get("_values", []):
                    collect_leaf_tests(ts, tests)
    failed = [t for t in tests if t[1] in ("Failure", "Failed")]
    return {
        "started": started,
        "ended": ended,
        "tests_count": val(metrics.get("testsCount")),
        "warnings": val(metrics.get("warningCount")),
        "action_failed": any(val(a.get("actionResult", {}).get("status")) == "failed" for a in actions),
        "tests": tests,
        "failed": failed,
    }


def display_name(name):
    """Drop the case count Swift Testing appends to a parameterized test: `foo(kind:) with 2 test cases` → `foo(kind:)`."""
    return CASE_COUNT.sub("", name)


def log_summary(lines):
    """Per-test results from the raw xcodebuild log.

    `tests` holds (duration, identifier) of every test that ended, passed or failed; `failed` the failed ones;
    `skipped` the skipped ones as (identifier, reason); `issues` the first recorded issue of each failed test as
    (location, message); `run` the figures of the closing "Test run with …" line.
    """
    suite = ""
    tests = []
    failed = []
    skipped = []
    issues = {}
    run = None
    for line in lines:
        line = line.rstrip("\n")
        suite_match = SUITE_LINE.match(line)
        if suite_match:
            # Swift Testing prints a suite name in quotes (`Suite "Foo" started`); the bundle omits them, and --expect
            # compares against those identifiers, so the quotes are formatting, not part of the name.
            suite = suite_match.group(1).strip('"')
            continue
        run_match = RUN_LINE.match(line)
        if run_match:
            run = run_match.groups()
            continue
        match = PASS_LINE.match(line)
        if match:
            tests.append((float(match.group(2)), f"{suite}/{display_name(match.group(1))}"))
            continue
        match = XCTEST_LINE.match(line)
        if match:
            tests.append((float(match.group(3)), match.group(1)))
            if match.group(2) == "failed":
                failed.append((float(match.group(3)), match.group(1)))
            continue
        match = SKIP_LINE.match(line)
        if match:
            reason = (match.group(2) or "").strip().strip('"')
            skipped.append((f"{suite}/{display_name(match.group(1))}", reason))
            continue
        match = FAIL_LINE.match(line)
        if match:
            tests.append((float(match.group(2)), f"{suite}/{display_name(match.group(1))}"))
            failed.append(tests[-1])
            continue
        match = ISSUE_LINE.match(line)
        if match:
            issues.setdefault(f"{suite}/{display_name(match.group(1))}", (match.group(2), match.group(3)))
    return {"tests": tests, "failed": failed, "skipped": skipped, "issues": issues, "run": run}


def slow_test_seconds():
    raw = os.environ.get("SLASHVIBE_TEST_SLOW_TEST_SECONDS", "30")
    try:
        return float(raw)
    except ValueError:
        print(f"SLASHVIBE_TEST_SLOW_TEST_SECONDS must be a number, got: {raw!r}",
              file=sys.stderr)
        sys.exit(2)


def identifier_matches(identifier, wanted):
    return identifier == wanted or identifier.startswith(wanted + "(")


def expect_matches(expect, bundle, log):
    """Whether an executed test corresponds to the `-only-testing:` identifier.

    The bundle records the suite as the struct name, which is what -only-testing: takes. The console prints
    the suite's display name, which may differ (`@Suite("BrowserSignInState")` on `BrowserSignInStateTests`),
    so the log identifiers are compared by the test function alone — a wrong identifier still executes nothing
    and matches no test function. An identifier that stops at a suite matches the tests that ran in it, as
    -only-testing: takes a suite alone.
    """
    wanted = expect.split("/", 1)[1] if "/" in expect else expect
    if bundle and any(wanted in ident.split("/") for _, _, ident in bundle["tests"]):
        return True
    if bundle and any(identifier_matches(ident, wanted) for _, _, ident in bundle["tests"]):
        return True
    wanted_test = wanted.rsplit("/", 1)[-1]
    # A skipped test matches too: its identifier was selected, and the summary names the reason it did not run.
    return bool(log) and any(
        identifier_matches(ident.rsplit("/", 1)[-1], wanted_test)
        for _, ident in log["tests"] + [(0, ident) for ident, _ in log["skipped"]]
    )


def render(bundle, log, stream):
    """Print the summary and return the exit code: 1 when a test failed or the xcodebuild action did."""
    results = log if log and (log["tests"] or log["skipped"]) else None
    if results is None and bundle is None:
        print("(no result bundle and no test lines in the raw log; build likely failed before testing)",
              file=stream)
        return 2
    print("-" * 64, file=stream)
    if bundle and bundle["started"] and bundle["ended"]:
        print(f"wall clock: {bundle['started']}  ->  {bundle['ended']}", file=stream)
    if bundle and bundle["tests_count"] is not None:
        print(f"tests: {bundle['tests_count']}  (warnings: {bundle['warnings'] or 0})", file=stream)
    action_failed = bool(bundle and bundle["action_failed"])
    if results is None:
        # The log holds no test lines (build failed before testing, or the run was quiet): the bundle is all there is.
        # The bundle names no reason; its status for a test that did not run is the only record.
        skipped = [(ident, "") for _, status, ident in bundle["tests"] if "skip" in status.lower()]
        tests = [(dur, ident) for dur, _, ident in bundle["tests"] if (ident, "") not in skipped]
        failed = [(dur, ident) for dur, status, ident in bundle["tests"] if status in ("Failure", "Failed")]
        issues = {}
        print("(no test lines in the raw log; counts come from the result bundle)", file=stream)
    else:
        tests, failed, skipped, issues = results["tests"], results["failed"], results["skipped"], results["issues"]
        if bundle and len(bundle["failed"]) != len(failed):
            print(f"result bundle and raw log disagree on failures: {len(bundle['failed'])} vs {len(failed)}"
                  " (the bundle drops failure events on some machines); FAILED and the counts come from the raw log",
                  file=stream)
    passed = len(tests) - len(failed)
    print(f"leaf tests: {len(tests)}  passed: {passed}  failed: {len(failed)}"
          + (f"  skipped: {len(skipped)}" if skipped else ""), file=stream)
    total_time = sum(t[0] for t in tests)
    print(f"total test time: {total_time:.1f}s", file=stream)
    if failed:
        print("FAILED:", file=stream)
        for dur, ident in failed:
            line = f"  X {ident} ({dur:.2f}s)"
            if ident in issues:
                location, message = issues[ident]
                line += f" — {location}: {message}"
            print(line, file=stream)
    if skipped:
        print("SKIPPED:", file=stream)
        for ident, reason in skipped:
            print(f"  ~ {ident}" + (f" — {reason}" if reason else ""), file=stream)
    if tests:
        print("slowest 5:", file=stream)
        for dur, ident in sorted(tests, reverse=True)[:5]:
            print(f"  {dur:.2f}s  {ident}", file=stream)
    print("-" * 64, file=stream)

    slow_threshold = slow_test_seconds()
    if slow_threshold > 0:
        slow = sorted((t for t in tests if t[0] >= slow_threshold), reverse=True)
        if slow:
            print(
                f"SLOW TEST WARNING: {len(slow)} test(s) took >= {slow_threshold:g}s "
                "(unit tests should stay fast; tune SLASHVIBE_TEST_SLOW_TEST_SECONDS):",
                file=sys.stderr)
            for dur, ident in slow:
                print(f"  {dur:.2f}s  {ident}", file=sys.stderr)
    if action_failed and not failed:
        print("xcodebuild action failed; inspect build/test diagnostics above", file=stream)
    return 1 if failed or action_failed else 0


def main():
    usage = "usage: test_summary.py <path-to-.xcresult> [<raw-xcodebuild-log>] [--expect <test-identifier>]"
    argv = sys.argv[1:]
    expect = None
    if "--expect" in argv:
        index = argv.index("--expect")
        if index != len(argv) - 2:
            print(usage, file=sys.stderr)
            return 2
        expect = argv[index + 1]
        del argv[index:]
    if len(argv) not in (1, 2):
        print(usage, file=sys.stderr)
        return 2
    bundle = bundle_summary(Path(argv[0]))
    if bundle is None:
        print(f"(could not read {argv[0]})", file=sys.stderr)
    log = None
    if len(argv) == 2:
        log_path = Path(argv[1])
        if log_path.exists():
            with log_path.open(encoding="utf-8", errors="replace") as handle:
                log = log_summary(handle)
    code = render(bundle, log, sys.stdout)
    if bundle is None and not (log and (log["tests"] or log["skipped"])):
        return code

    # --expect: exit 3 unless an executed test corresponds to the identifier. A wrong -only-testing: still yields a
    # bundle whose only leaves are the "Selected tests" / ".xctest" containers, so a leaf count alone cannot tell
    # "ran nothing" from "ran one". The bundle records identifiers as `<Suite>/<test>()` without the target segment
    # that -only-testing: takes, and parameterized tests append their arguments after the parentheses.
    if expect is not None and not expect_matches(expect, bundle, log):
        print(f"NO MATCH: no executed test corresponds to '{expect}'", file=sys.stderr)
        return 3
    return code


if __name__ == "__main__":
    sys.exit(main())
