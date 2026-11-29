#!/usr/bin/env python3
"""Per-domain test-declaration budget guard.

docs/architecture/testing.md "Test boundaries and budgets" fixes a ceiling on the number
of `@Test` declarations per domain. Growth past the ceiling is a design
problem — merge same-layer duplicates first — not a number to raise. This
guard makes the documented contract fail loudly instead of drifting silently.

Counting is textual: every `@Test` on a non-comment line counts once, whether
it is a plain test, a parameterized table, or carries traits. That matches how
the budget table is written (declarations, not leaf cases).

Run with --report to print the table without failing.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
TESTS = ROOT / "Tests"

TEST_DECL = re.compile(r"@Test\b")

# Domain -> (budget, [path prefixes]). First match wins; order matters.
DOMAINS: list[tuple[str, int, tuple[str, ...]]] = [
    (
        "AgentMonitor",
        650,
        (
            "Tests/SlashVibeLogicTests/App/AgentMonitor/",
            "Tests/SlashVibeTests/AgentMonitor/",
        ),
    ),
    (
        "DevicePlugins",
        240,
        ("Tests/SlashVibeLogicTests/DevicePlugins/",),
    ),
    (
        "Voice",
        200,
        (
            "Tests/SlashVibeLogicTests/App/Voice/",
            "Tests/SlashVibeTests/Voice/",
        ),
    ),
    (
        "Device",
        930,
        (
            "Tests/SlashVibeLogicTests/Device/",
            "Tests/SlashVibeLogicTests/DeviceAudio/",
            "Tests/SlashVibeTests/Device/",
            "Tests/SlashVibeTests/FirmwareUpdate/",
            "Tests/SlashVibeTests/Display/",
        ),
    ),
    (
        "AppPresentation",
        220,
        (
            "Tests/SlashVibeLogicTests/Onboarding/",
            "Tests/SlashVibeLogicTests/App/Records/",
            "Tests/SlashVibeLogicTests/Update/",
            "Tests/SlashVibeTests/AppShell/",
            "Tests/SlashVibeTests/Onboarding/",
            "Tests/SlashVibeTests/Records/",
            "Tests/SlashVibeTests/Update/",
            "Tests/SlashVibeTests/Settings/",
        ),
    ),
    (
        "AppFeatures",
        160,
        (
            "Tests/SlashVibeLogicTests/App/",
            "Tests/SlashVibeLogicTests/HostEnvironment/",
            "Tests/SlashVibeTests/Auth/",
            "Tests/SlashVibeTests/Dictionary/",
            "Tests/SlashVibeTests/Localization/",
        ),
    ),
]

SUPPORT = "/Support/"


def count_tests(path: Path) -> int:
    total = 0
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        stripped = line.lstrip()
        if stripped.startswith("//") or stripped.startswith("*"):
            continue
        total += len(TEST_DECL.findall(stripped))
    return total


def main(argv: list[str]) -> int:
    report_only = "--report" in argv
    unknown = [a for a in argv if a not in {"--report"}]
    if unknown:
        print(f"unknown argument: {unknown[0]}", file=sys.stderr)
        return 2

    counts = {name: 0 for name, _, _ in DOMAINS}
    counts.setdefault("Unassigned", 0)

    for path in sorted(TESTS.rglob("*.swift")):
        if SUPPORT in str(path):
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if TEST_DECL.search(text) is None:
            continue
        rel = str(path.relative_to(ROOT))
        n = count_tests(path)
        for name, _, prefixes in DOMAINS:
            if rel.startswith(prefixes):
                counts[name] += n
                break
        else:
            counts["Unassigned"] += n
            print(f"unassigned test file (no domain budget): {rel}", file=sys.stderr)

    failures = []
    print(f"{'domain':<16}{'tests':>7}{'budget':>8}{'margin':>8}")
    for name, budget, _ in DOMAINS:
        used = counts[name]
        margin = budget - used
        print(f"{name:<16}{used:>7}{budget:>8}{margin:>8}")
        if margin < 0:
            failures.append(f"{name}: {used} @Test declarations, budget {budget} ({-margin} over)")

    if counts["Unassigned"]:
        print(f"{'unassigned':<16}{counts['Unassigned']:>7}{'-':>8}{'-':>8}")

    if failures:
        if report_only:
            print("budget exceeded (report only)", file=sys.stderr)
            return 0
        print("", file=sys.stderr)
        print("test budget exceeded — merge same-layer duplicates before adding cases", file=sys.stderr)
        print('(docs/architecture/testing.md "Test boundaries and budgets")', file=sys.stderr)
        for failure in failures:
            print(f"  {failure}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
