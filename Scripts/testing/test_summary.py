#!/usr/bin/env python3
"""Print a compact summary from an xcodebuild .xcresult bundle.

Usage: test_summary.py <path-to-.xcresult>

Keeps agent context windows small after a quiet `xcodebuild test` run:
wall clock, counts, total test time, slowest tests, and failed identifiers.

Leaf tests at or above SLASHVIBE_TEST_SLOW_TEST_SECONDS (default 30, 0=off)
draw a stderr warning — unit tests are expected to stay fast; the slowest-N
list alone does not force anyone to look at it.
"""
import json
import os
import subprocess
import sys
from pathlib import Path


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


def slow_test_seconds():
    raw = os.environ.get("SLASHVIBE_TEST_SLOW_TEST_SECONDS", "30")
    try:
        return float(raw)
    except ValueError:
        print(f"SLASHVIBE_TEST_SLOW_TEST_SECONDS must be a number, got: {raw!r}",
              file=sys.stderr)
        sys.exit(2)


def main():
    usage = "usage: test_summary.py <path-to-.xcresult> [--expect <test-identifier>]"
    # Accepted shapes: <bundle>   |   <bundle> --expect <id>
    argv = sys.argv[1:]
    expect = None
    if len(argv) == 3 and argv[1] == "--expect":
        expect = argv[2]
        argv = [argv[0]]
    if len(argv) != 1:
        print(usage, file=sys.stderr)
        return 2
    xcresult = Path(argv[0])
    if not xcresult.exists():
        print(f"(no result bundle at {xcresult}; build likely failed before testing)",
              file=sys.stderr)
        return 2

    inv = xcresulttool([], xcresult)
    if inv is None:
        print(f"(could not read {xcresult})", file=sys.stderr)
        return 2

    started = ended = None
    tests_count = warnings = None
    actions = inv.get("actions", {}).get("_values", [])
    for a in actions:
        if started is None:
            started = val(a.get("startedTime"))
            ended = val(a.get("endedTime"))
    m = inv.get("metrics", {})
    tests_count = val(m.get("testsCount"))
    warnings = val(m.get("warningCount"))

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

    total = len(tests)
    passed = sum(1 for t in tests if t[1] == "Success")
    failed = [t for t in tests if t[1] in ("Failure", "Failed")]
    action_failed = any(val(a.get("actionResult", {}).get("status")) == "failed" for a in actions)
    total_time = sum(t[0] for t in tests)

    print("-" * 64)
    if started and ended:
        print(f"wall clock: {started}  ->  {ended}")
    if tests_count is not None:
        print(f"tests: {tests_count}  (warnings: {warnings or 0})")
    print(f"leaf tests: {total}  passed: {passed}  failed: {len(failed)}")
    print(f"total test time: {total_time:.1f}s")
    if failed:
        print("FAILED:")
        for dur, _, ident in failed:
            print(f"  X {ident} ({dur:.2f}s)")
    if tests:
        print("slowest 5:")
        for dur, _, ident in sorted(tests, reverse=True)[:5]:
            print(f"  {dur:.2f}s  {ident}")
    print("-" * 64)

    # --expect: exit 3 unless an executed test corresponds to the identifier. A wrong -only-testing: still yields a
    # bundle whose only leaves are the "Selected tests" / ".xctest" containers, so a leaf count alone cannot tell
    # "ran nothing" from "ran one". The bundle records identifiers as `<Suite>/<test>()` without the target segment
    # that -only-testing: takes, and parameterized tests append their arguments after the parentheses.
    if expect is not None:
        wanted = expect.split("/", 1)[1] if "/" in expect else expect
        matched = any(
            ident == wanted or ident.startswith(wanted + "(")
            for _, _, ident in tests
        )
        if not matched:
            print(f"NO MATCH: no executed test corresponds to '{expect}'", file=sys.stderr)
            return 3

    slow_threshold = slow_test_seconds()
    if slow_threshold > 0:
        slow = sorted((t for t in tests if t[0] >= slow_threshold), reverse=True)
        if slow:
            print(
                f"SLOW TEST WARNING: {len(slow)} test(s) took >= {slow_threshold:g}s "
                "(unit tests should stay fast; tune SLASHVIBE_TEST_SLOW_TEST_SECONDS):",
                file=sys.stderr)
            for dur, _, ident in slow:
                print(f"  {dur:.2f}s  {ident}", file=sys.stderr)
    if action_failed and not failed:
        print("xcodebuild action failed; inspect build/test diagnostics above")
    return 1 if failed or action_failed else 0


if __name__ == "__main__":
    sys.exit(main())
