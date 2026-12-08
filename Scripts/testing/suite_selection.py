#!/usr/bin/env python3
"""Unified test-suite enumeration and xcodebuild argument planning.

Single source of truth for what `run_tests.sh` executes. `scan` walks the two
test roots once and yields every addressable suite, keyed by type name;
`plan` turns a scope / layer / filter / shard request into the exact
`-only-testing:` / `-skip-testing:` arguments plus phase switches.

Invariants pinned here (previously spread across run_tests.sh):

- A suite's identifier is its type name. xcodebuild matches -only-testing:Target/Name
  against every suite whose type name contains Name, whatever display name the
  @Suite carries, so a suite whose display name differs from its type name would
  silently never run. The scan keys suites by type name, and a type name inside
  another one is a hard error naming both.
- A name that is a file's own runs the file's every suite: `-only-testing` of
  the suite a test file is named after brings the file's other suites along,
  while naming one of those runs it alone. Shard shares are therefore taken
  over files, so that no suite runs in two shards.
- Every file containing @Test must carry an explicit @Suite: implicit suites
  are invisible to the scanner and can only land in the skip-complement catch
  -all shard, so they are rejected up front.
- software scope = all logic suites minus the device subset (logic side uses
  -only-testing) and hosted side skips every hosted device suite.
- Sharding is round-robin over the files of the scope-effective logic suites,
  the largest file first. The last shard inverts to
  -skip-testing over the FULL enumerated list (all suites minus its own
  share), so implicit/nested suites that the scanner cannot see still execute
  exactly once in the catch-all shard. Device suites under software scope are
  excluded via the same skip list.
- --filter overrides the scope selection entirely (matched per target;
  empty target ⇒ that phase is skipped) and always runs serially.
- --layer keeps one test layer inside the scope and the filter. The layer is
  read from the path: a file under an `Integration/` folder is integration,
  any other file is unit. The integration layer is always an explicit
  -only-testing list, so a target without an integration suite has its phase
  switched off; no arguments would mean "run every suite" to xcodebuild. The
  unit layer keeps each scope's own shape and skips what was left out. The
  software scope skips the hosted device suites of every layer, whatever
  layer it runs.
- A shard whose share is empty runs no logic phase, for the same reason.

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
# A test file under an `Integration/` folder belongs to the integration layer and every other test file to the unit
# layer (docs/architecture/testing.md "Where tests and fixtures live"). The layer is read from the path, so the scan
# output carries no extra field.
INTEGRATION_SUBDIR = "Integration"
LAYERS = ("unit", "integration")

# A suite is addressed by its type name: xcodebuild matches -only-testing:Target/Name against every suite whose type name
# contains Name, and a display name plays no part in it. @Suite itself is the suite marker, and the type name is not required
# to carry a Tests suffix (annotated harnesses also run and must be addressable); arguments allow two levels of nested
# parentheses (.timeLimit(.minutes(1)) is three: trait list + timeLimit + minutes), and the modifier position allows
# attributes such as @MainActor.
SUITE_PATTERN = re.compile(
    r'@Suite\s*(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))?\s*(?:@\w+\s+)*'
    r'(?:public\s+|final\s+|internal\s+|private\s+|open\s+)*'
    r'(?:struct|actor|class)\s+([A-Za-z0-9_]+)\b'
)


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
                found.append(match.group(2))
            suites.extend({"id": s, "target": target, "path": str(path.relative_to(repo))} for s in found)
            if "@Test" in text and not found:
                implicit.append(str(path.relative_to(repo)))
    # xcodebuild runs every suite whose type name contains the identifier it is given, so one suite name inside another
    # would run the longer one a second time wherever the shorter one is asked for.
    inside = sorted({(a["id"], b["id"]) for a in suites for b in suites
                     if a["target"] == b["target"] and a["id"] != b["id"] and a["id"] in b["id"]})
    if inside:
        print(
            f"error: a suite name inside another one makes xcodebuild run both under the shorter one: {inside}",
            file=sys.stderr,
        )
        sys.exit(1)
    return suites, implicit


def file_size(path: Path) -> int:
    """A file's size in bytes; 0 for a file the scan names and the tree no longer holds."""
    try:
        return path.stat().st_size
    except OSError:
        return 0


def is_device(suite) -> bool:
    return suite["path"].startswith(f"{LOGIC_ROOT}/{DEVICE_SUBDIR}/") or \
        suite["path"].startswith(f"{HOSTED_ROOT}/{DEVICE_SUBDIR}/")


def layer_of(suite) -> str:
    return "integration" if f"/{INTEGRATION_SUBDIR}/" in suite["path"] else "unit"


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


def plan(repo: Path, scope: str, shard_total: int, shard_index, needles, scan_file=None, layer="all"):
    """All selection semantics in one place; returns line tuples for output.

    IMPLICIT lines ride along for the parent run to enforce (files with @Test but no explicit
    @Suite are invisible to the scan and can only fall into the skip-fallback slice, so they must be rejected); shard child processes
    ignore them (the parent has already blocked them). When scan_file is non-empty, replay the persisted scan instead of rescanning the directory.
    `layer` keeps one test layer ("unit" or "integration"); "all" keeps both.
    """
    all_suites, implicit = load_scan(Path(scan_file)) if scan_file else scan_repo(repo)
    suites = [s for s in all_suites if layer == "all" or layer_of(s) == layer]
    # Suite-name order determines shard slicing and output order (same order as the old collect_test_suites).
    logic_all = sorted(s["id"] for s in suites if s["target"] == LOGIC_TARGET)
    hosted_all = sorted(s["id"] for s in suites if s["target"] == HOSTED_TARGET)
    # Every logic suite whatever its layer: the tail shard skips the complement over the full list, so a layer selection
    # also keeps the other layer out of the catch-all shard.
    logic_every = sorted(s["id"] for s in all_suites if s["target"] == LOGIC_TARGET)
    # The device suites of the selected layer, in name order: a replayed scan lists suites by name and a fresh one by
    # path, and both must plan the same arguments.
    logic_device = sorted(s["id"] for s in suites if s["target"] == LOGIC_TARGET and is_device(s))
    hosted_device = sorted(s["id"] for s in suites if s["target"] == HOSTED_TARGET and is_device(s))
    # The hosted device suites of every layer: the software scope leaves them out by name whatever layer it runs, so the
    # names cannot come from the selected layer alone.
    hosted_device_every = sorted(s["id"] for s in all_suites if s["target"] == HOSTED_TARGET and is_device(s))
    counts = (
        ("COUNT_LOGIC_DEVICE", str(len(logic_device))),
        ("COUNT_HOSTED_DEVICE", str(len(hosted_device))),
    )

    if scope == "software":
        device_set, hosted_device_set = set(logic_device), set(hosted_device_every)
        logic_ids = [s for s in logic_all if s not in device_set]
        hosted_ids = [s for s in hosted_all if s not in hosted_device_set]
    elif scope == "device":
        logic_ids, hosted_ids = list(logic_device), list(hosted_device)
    else:
        logic_ids, hosted_ids = list(logic_all), list(hosted_all)

    if shard_index is not None:
        # Single-shard child process: the parent has already run build-for-testing; only select its own share of tests.
        implicit = []
        # The share is taken over files: xcodebuild runs a file's every suite when it is given the name of the suite the file is
        # named after, so a file split between two shards would have those suites run twice.
        path_of = {s["id"]: s["path"] for s in suites}
        files = []
        for suite_id in logic_ids:
            if path_of[suite_id] not in files:
                files.append(path_of[suite_id])
        # The largest files go first and round-robin spreads them. One shard sets the run's time: in path order the heavy
        # suites of one folder land together, and a file's size is the cheap stand-in for how long its tests take.
        files.sort(key=lambda path: (-file_size(repo / path), path))
        share = {path for i, path in enumerate(files) if i % shard_total == shard_index}
        mine = [s for s in logic_ids if path_of[s] in share]
        if shard_index == shard_total - 1:
            mine_set = set(mine)
            args = [f"-skip-testing:{LOGIC_TARGET}/{s}"
                    for s in logic_every if s not in mine_set]
        else:
            args = [f"-only-testing:{LOGIC_TARGET}/{s}" for s in mine]
        # A share is empty when there are more shards than suites. With no arguments xcodebuild would run every suite in
        # that shard, so an empty non-tail shard runs no logic phase. The tail shard keeps its phase: its skip list is the
        # catch-all for suites the scanner cannot see.
        runs = bool(args) or shard_index == shard_total - 1
        return [("RUN_LOGIC", "1" if runs else "0"), ("RUN_HOSTED", "0")] + \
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

    if layer == "integration":
        return [("RUN_LOGIC", "1" if logic_ids else "0"), ("RUN_HOSTED", "1" if hosted_ids else "0")] + \
            [("ARG_LOGIC", f"-only-testing:{LOGIC_TARGET}/{s}") for s in logic_ids] + \
            [("ARG_HOSTED", f"-only-testing:{HOSTED_TARGET}/{s}") for s in hosted_ids] + \
            [("IMPLICIT", p) for p in implicit] + list(counts)

    # unit or all: each scope keeps its own shape, and the suites the layer leaves out are skipped by name.
    def left_out(target):
        return sorted(s["id"] for s in all_suites
                      if s["target"] == target and layer != "all" and layer_of(s) != layer
                      and (scope == "all" or is_device(s) == (scope == "device")))

    logic_args, hosted_args = [], []
    if scope == "all":
        logic_args = [f"-skip-testing:{LOGIC_TARGET}/{s}" for s in left_out(LOGIC_TARGET)]
        hosted_args = [f"-skip-testing:{HOSTED_TARGET}/{s}" for s in left_out(HOSTED_TARGET)]
    elif scope == "software":
        logic_args = [f"-only-testing:{LOGIC_TARGET}/{s}" for s in logic_ids]
        hosted_args = [f"-skip-testing:{HOSTED_TARGET}/{s}" for s in hosted_device_every]
        hosted_args += [f"-skip-testing:{HOSTED_TARGET}/{s}" for s in left_out(HOSTED_TARGET)]
    else:
        logic_args = [f"-only-testing:{LOGIC_TARGET}/{s}" for s in logic_ids]
        hosted_args = [f"-only-testing:{HOSTED_TARGET}/{s}" for s in hosted_ids]
    return [("RUN_LOGIC", "1"), ("RUN_HOSTED", "1")] + \
        [("ARG_LOGIC", a) for a in logic_args] + \
        [("ARG_HOSTED", a) for a in hosted_args] + \
        [("IMPLICIT", p) for p in implicit] + list(counts)


def emit_plan(repo: Path, scope: str, shard_total: int, shard_index, needles, scan_file=None, layer="all"):
    if shard_index is not None and not 0 <= shard_index < shard_total:
        print(f"error: --shard-index must be within [0, {shard_total})", file=sys.stderr)
        sys.exit(2)
    lines = plan(repo, scope, shard_total, shard_index, needles, scan_file, layer)
    # A shard child always takes its lines: an empty share is a phase switched off (RUN_LOGIC 0), not an error.
    if shard_index is not None or dict(lines).get("RUN_LOGIC") == "1" or dict(lines).get("RUN_HOSTED") == "1":
        for key, value in lines:
            print(f"{key}\t{value}")
        return True
    if needles:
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
    elif layer == "integration":
        print(f"error: no integration-layer suites under scope '{scope}'", file=sys.stderr)
    return False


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
    p_plan.add_argument("--layer", choices=("all",) + LAYERS, default="all",
                        help="keep one test layer (unit or integration) inside the scope and the filter")

    args = parser.parse_args()
    if args.command == "scan":
        emit_scan(args.repo)
        return
    if not emit_plan(args.repo, args.scope, args.shards, args.shard_index,
                     filter_needles(args.filter), args.scan_file, args.layer):
        selected = f"scope={args.scope}, layer={args.layer}"
        if args.filter:
            selected += f", filter={args.filter}"
        print(f"error: no suites selected ({selected})", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
