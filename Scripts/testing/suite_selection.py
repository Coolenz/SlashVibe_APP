#!/usr/bin/env python3
"""Unified test-suite enumeration and xcodebuild argument planning.

Single source of truth for what `run_tests.sh` executes. `scan` walks the two
test roots once and yields every addressable suite (with charset guard);
`plan` turns a scope / filter / shard request into the exact `-only-testing:`
/ `-skip-testing:` arguments plus phase switches.

Invariants pinned here (previously spread across run_tests.sh):

- Suite identifiers must match [A-Za-z0-9_]: xcodebuild's -only/-skip-testing
  silently never matches spaces, hyphens, or CJK display names, which would
  make scope filtering and sharding silently lose suites. Bad identifiers are
  a hard error naming the offenders.
- Every file containing @Test must carry an explicit @Suite: implicit suites
  are invisible to the scanner and can only land in the skip-complement catch
  -all shard, so they are rejected up front.
- software scope = all logic suites minus the device subset (logic side uses
  -only-testing) and hosted side skips every hosted device suite.
- Sharding is round-robin over the scope-effective logic suites. The last
  shard inverts to -skip-testing over the FULL enumerated list (all suites
  minus its own share), so implicit/nested suites that the scanner cannot
  see still execute exactly once in the catch-all shard. Device suites under
  software scope are excluded via the same skip list.
- --filter overrides the scope selection entirely (matched per target;
  empty target ⇒ that phase is skipped) and always runs serially.

Output protocol (both subcommands, stdout): TAB-separated key/value lines.

    scan:    SUITE<TAB><target><TAB><suite-id><TAB><repo-relative-path>
             IMPLICIT<TAB><repo-relative-path>
             DEVICE_LOGIC<TAB><count>
             DEVICE_HOSTED<TAB><count>
    plan:    RUN_LOGIC<TAB><0|1>
             RUN_HOSTED<TAB><0|1>
             ARG_LOGIC<TAB><-only-testing:…|-skip-testing:…>
             ARG_HOSTED<TAB><…>
             COUNT_LOGIC_DEVICE<TAB><n>
             COUNT_HOSTED_DEVICE<TAB><n>

`plan --scan-file` replays a persisted scan instead of re-walking the tree:
the sharded parent scans once, hands the file to its children, and each child
plans its slice without repeating the file walk.
"""

import argparse
import re
import sys
from pathlib import Path

LOGIC_TARGET = "SlashVibeLogicTests"
HOSTED_TARGET = "SlashVibeTests"
LOGIC_ROOT = Path("Tests") / LOGIC_TARGET
HOSTED_ROOT = Path("Tests") / HOSTED_TARGET
DEVICE_SUBDIR = "Device"

# A @Suite may carry a display name; the -only/-skip-testing identifier of xcodebuild uses the display name (the type name only
# when there is none), and only accepts [A-Za-z0-9_] — spaces, hyphens and CJK display names are all silently
# unaddressable (scope filtering and sharding would both miss them), so the enumeration side reports an explicit error. @Suite itself is the suite marker,
# and the type name is not required to carry a Tests suffix (annotated harnesses also run and must be addressable); arguments
# allow two levels of nested parentheses (.timeLimit(.minutes(1)) is three: trait list + timeLimit +
# minutes), and the modifier position allows attributes such as @MainActor.
SUITE_PATTERN = re.compile(
    r'@Suite\s*(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))?\s*(?:@\w+\s+)*'
    r'(?:public\s+|final\s+|internal\s+|private\s+|open\s+)*'
    r'(?:struct|actor|class)\s+([A-Za-z0-9_]+)\b'
)
IDENTIFIER_PATTERN = re.compile(r"[A-Za-z0-9_]+")


def scan_repo(repo: Path):
    """One pass over both test roots → (suites, implicit_violation_paths)."""
    suites = []
    implicit = []
    for root, target in ((LOGIC_ROOT, LOGIC_TARGET), (HOSTED_ROOT, HOSTED_TARGET)):
        base = repo / root
        if not base.is_dir():
            print(f"error: configured test root is missing: {base}", file=sys.stderr)
            sys.exit(1)
        for path in sorted(base.rglob("*.swift")):
            if "/Support/" in str(path):
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            found = []
            for match in SUITE_PATTERN.finditer(text):
                args = match.group(1) or ""
                display = re.search(r'"([^"]+)"', args)
                found.append(display.group(1) if display else match.group(2))
            suites.extend({"id": s, "target": target, "path": str(path.relative_to(repo))} for s in found)
            if "@Test" in text and not found:
                implicit.append(str(path.relative_to(repo)))
    bad = sorted({s["id"] for s in suites if not IDENTIFIER_PATTERN.fullmatch(s["id"])})
    if bad:
        print(
            f"error: suite identifiers outside [A-Za-z0-9_] are not addressable "
            f"by -only/-skip-testing: {bad}",
            file=sys.stderr,
        )
        sys.exit(1)
    return suites, implicit


def is_device(suite) -> bool:
    return suite["path"].startswith(f"{LOGIC_ROOT}/{DEVICE_SUBDIR}/") or \
        suite["path"].startswith(f"{HOSTED_ROOT}/{DEVICE_SUBDIR}/")


def emit_scan(repo: Path):
    suites, implicit = scan_repo(repo)
    for suite in sorted(suites, key=lambda s: s["target"] + "/" + s["id"]):
        print(f"SUITE\t{suite['target']}\t{suite['id']}\t{suite['path']}")
    for path in implicit:
        print(f"IMPLICIT\t{path}")
    print(f"DEVICE_LOGIC\t{sum(1 for s in suites if s['target'] == LOGIC_TARGET and is_device(s))}")
    print(f"DEVICE_HOSTED\t{sum(1 for s in suites if s['target'] == HOSTED_TARGET and is_device(s))}")


def load_scan(path: Path):
    """Replay a persisted scan (--scan-file): fields are identical to the emit_scan output."""
    suites, implicit = [], []
    for line in path.read_text(encoding="utf-8").splitlines():
        fields = line.split("\t")
        if fields[0] == "SUITE" and len(fields) == 4:
            suites.append({"target": fields[1], "id": fields[2], "path": fields[3]})
        elif fields[0] == "IMPLICIT":
            implicit.append(fields[1])
    return suites, implicit


def filter_needles(raw: str):
    return [n.strip().lower() for n in raw.split(",") if n.strip()]


def plan(repo: Path, scope: str, shard_total: int, shard_index, needles, scan_file=None):
    """All selection semantics in one place; returns line tuples for output.

    IMPLICIT lines ride along for the parent run to enforce (files with @Test but no explicit
    @Suite are invisible to the scan and can only fall into the skip-fallback slice, so they must be rejected); shard child processes
    ignore them (the parent has already blocked them). When scan_file is non-empty, replay the persisted scan instead of rescanning the directory.
    """
    suites, implicit = load_scan(Path(scan_file)) if scan_file else scan_repo(repo)
    # Suite-name order determines shard slicing and output order (same order as the old collect_test_suites).
    logic_all = sorted(s["id"] for s in suites if s["target"] == LOGIC_TARGET)
    hosted_all = sorted(s["id"] for s in suites if s["target"] == HOSTED_TARGET)
    logic_device = [s["id"] for s in suites
                    if s["target"] == LOGIC_TARGET and is_device(s)]
    hosted_device = [s["id"] for s in suites
                     if s["target"] == HOSTED_TARGET and is_device(s)]
    counts = (
        ("COUNT_LOGIC_DEVICE", str(len(logic_device))),
        ("COUNT_HOSTED_DEVICE", str(len(hosted_device))),
    )

    if shard_index is not None:
        # Single-shard child process: the parent has already run build-for-testing; only select its own share of tests.
        implicit = []
        if scope == "software":
            device_set = set(logic_device)
            effective = [s for s in logic_all if s not in device_set]
        elif scope == "device":
            effective = list(logic_device)
        else:
            effective = list(logic_all)
        mine = [s for i, s in enumerate(effective) if i % shard_total == shard_index]
        args = []
        if shard_index == shard_total - 1:
            mine_set = set(mine)
            args = [f"-skip-testing:{LOGIC_TARGET}/{s}"
                    for s in logic_all if s not in mine_set]
        else:
            args = [f"-only-testing:{LOGIC_TARGET}/{s}" for s in mine]
        return [("RUN_LOGIC", "1"), ("RUN_HOSTED", "0")] + \
            [("ARG_LOGIC", a) for a in args] + \
            [("IMPLICIT", p) for p in implicit] + list(counts)

    if needles:
        # --filter path: select suites by test source path, replacing scope selection; whichever
        # target is hit, only that phase runs.
        matched = {"logic": [], "hosted": []}
        for suite in suites:
            rel = suite["path"].lower()
            if any(n in rel for n in needles):
                matched["logic" if suite["target"] == LOGIC_TARGET else "hosted"].append(suite["id"])
        matched["logic"].sort()
        matched["hosted"].sort()
        return [
            ("RUN_LOGIC", "1" if matched["logic"] else "0"),
            ("RUN_HOSTED", "1" if matched["hosted"] else "0"),
        ] + [("ARG_LOGIC", f"-only-testing:{LOGIC_TARGET}/{s}") for s in matched["logic"]] + \
            [("ARG_HOSTED", f"-only-testing:{HOSTED_TARGET}/{s}") for s in matched["hosted"]] + \
            [("IMPLICIT", p) for p in implicit] + list(counts)

    logic_args, hosted_args = [], []
    if scope == "software":
        device_set = set(logic_device)
        logic_args = [f"-only-testing:{LOGIC_TARGET}/{s}"
                      for s in logic_all if s not in device_set]
        hosted_args = [f"-skip-testing:{HOSTED_TARGET}/{s}" for s in hosted_device]
    elif scope == "device":
        logic_args = [f"-only-testing:{LOGIC_TARGET}/{s}" for s in logic_device]
        hosted_args = [f"-only-testing:{HOSTED_TARGET}/{s}" for s in hosted_device]
    return [("RUN_LOGIC", "1"), ("RUN_HOSTED", "1")] + \
        [("ARG_LOGIC", a) for a in logic_args] + \
        [("ARG_HOSTED", a) for a in hosted_args] + \
        [("IMPLICIT", p) for p in implicit] + list(counts)


def emit_plan(repo: Path, scope: str, shard_total: int, shard_index, needles, scan_file=None):
    if shard_index is not None and not 0 <= shard_index < shard_total:
        print(f"error: --shard-index must be within [0, {shard_total})", file=sys.stderr)
        sys.exit(2)
    lines = plan(repo, scope, shard_total, shard_index, needles, scan_file)
    has_match = any(k in {"ARG_LOGIC", "ARG_HOSTED"} for k, _ in lines)
    if needles and not has_match:
        # Consistent with the old --filter behavior: zero hits is a caller argument error, not an empty run.
        # --filter matches suite *source paths*. A value shaped like `<...>/<Suite>/<test>` is a test identifier:
        # its parent still names a suite file, which is the tell that the caller wanted one test, not one suite.
        suites, _ = load_scan(Path(scan_file)) if scan_file else scan_repo(repo)
        paths = [s["path"].lower() for s in suites]
        parents = [n.rsplit("/", 1)[0] for n in needles if "/" in n]
        looks_like_test_id = any(
            parent in rel for parent in parents for rel in paths
        )
        if looks_like_test_id:
            print("error: --filter selects suites by source path and does not take a test name; "
                  "to run one test use Scripts/testing/run_single_test.sh <Target>/<Suite>/<test>",
                  file=sys.stderr)
        return False
    for key, value in lines:
        print(f"{key}\t{value}")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)

    p_scan = sub.add_parser("scan", help="enumerate suites + implicit-suite violations")
    p_scan.add_argument("repo", type=Path)

    p_plan = sub.add_parser("plan", help="xcodebuild arg planning for one run")
    p_plan.add_argument("repo", type=Path)
    p_plan.add_argument("--scope", choices=["software", "device", "all"], required=True)
    p_plan.add_argument("--filter", default="", help="comma-separated path substrings (any-of)")
    p_plan.add_argument("--shards", type=int, default=1, help="shard total for --shard-index")
    p_plan.add_argument("--shard-index", type=int, default=None,
                        help="emit this shard's slice instead of a full plan")
    p_plan.add_argument("--scan-file", default=None,
                        help="replay a persisted `scan` output instead of re-walking the tree")

    args = parser.parse_args()
    if args.command == "scan":
        emit_scan(args.repo)
        return
    if not emit_plan(args.repo, args.scope, args.shards, args.shard_index,
                     filter_needles(args.filter), args.scan_file):
        print("error: filter matched no suites", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
