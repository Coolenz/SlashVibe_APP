import importlib.util
import pathlib
import subprocess
import sys
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "Scripts" / "testing" / "suite_selection.py"
SPEC = importlib.util.spec_from_file_location("suite_selection", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)


def write(path: pathlib.Path, text: str):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def make_repo(base: pathlib.Path) -> pathlib.Path:
    write(base / "Tests/SlashVibeLogicTests/Device/AlphaDeviceTests.swift",
          "@Suite struct AlphaDeviceTests { @Test func a() {} }")
    write(base / "Tests/SlashVibeLogicTests/Device/BetaDeviceTests.swift",
          "@Suite struct BetaDeviceTests { @Test func b() {} }")
    write(base / "Tests/SlashVibeLogicTests/General/GammaTests.swift",
          "@Suite struct GammaTests { @Test func c() {} }")
    write(base / "Tests/SlashVibeLogicTests/General/DeltaTests.swift",
          "@Suite(.timeLimit(.minutes(1))) struct DeltaTests { @Test func d() {} }")
    write(base / "Tests/SlashVibeTests/Device/HostedDeviceTests.swift",
          "@Suite struct HostedDeviceTests { @Test func e() {} }")
    write(base / "Tests/SlashVibeTests/General/HostedGeneralTests.swift",
          "@MainActor @Suite final class HostedGeneralTests { @Test func f() {} }")
    # @Suite types without a Tests suffix are also suites and must be enumerable and addressable.
    write(base / "Tests/SlashVibeLogicTests/General/SomeHarness.swift",
          "@Suite struct SomeHarness { @Test func i() {} }")
    # The Support directory is skipped as a whole: suites inside must not enter enumeration.
    write(base / "Tests/SlashVibeTests/Support/SupportDoubleTests.swift",
          "@Suite struct SupportDoubleTests { @Test func g() {} }")
    # Contains @Test without an explicit @Suite: an implicit suite is a violation and must be reported.
    write(base / "Tests/SlashVibeLogicTests/General/ImplicitFile.swift",
          "import Testing\nfunc helper() {}\n@Test func looseTest() {}")
    return base


class ScanTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.repo = make_repo(pathlib.Path(self._tmp.name))

    def tearDown(self):
        self._tmp.cleanup()

    def test_scan_reports_suites_counts_and_implicit(self):
        suites, implicit = MODULE.scan_repo(self.repo)
        ids = sorted(s["id"] for s in suites)
        self.assertEqual(ids, [
            "AlphaDeviceTests", "BetaDeviceTests", "DeltaTests", "GammaTests",
            "HostedDeviceTests", "HostedGeneralTests", "SomeHarness",
        ])
        self.assertEqual(implicit, ["Tests/SlashVibeLogicTests/General/ImplicitFile.swift"])

    def test_scan_rejects_unaddressable_display_names(self):
        write(self.repo / "Tests/SlashVibeLogicTests/General/EvilTests.swift",
              '@Suite("bad name") struct EvilTests { @Test func h() {} }')
        with self.assertRaises(SystemExit) as ctx:
            MODULE.scan_repo(self.repo)
        self.assertEqual(ctx.exception.code, 1)


class PlanTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.repo = make_repo(pathlib.Path(self._tmp.name))
        self.plan = lambda **kw: MODULE.plan(self.repo, kw.pop("scope"), kw.pop("shards", 1),
                                             kw.pop("shard_index", None), kw.pop("needles", []))
        self.args = lambda lines, key: [v for k, v in lines if k == key]
        self.value = lambda lines, key: dict(lines)[key]

    def tearDown(self):
        self._tmp.cleanup()

    def test_software_scope_excludes_device_on_both_sides(self):
        lines = self.plan(scope="software")
        self.assertEqual(self.args(lines, "ARG_LOGIC"), [
            "-only-testing:SlashVibeLogicTests/DeltaTests",
            "-only-testing:SlashVibeLogicTests/GammaTests",
            "-only-testing:SlashVibeLogicTests/SomeHarness",
        ])
        self.assertEqual(self.args(lines, "ARG_HOSTED"),
                         ["-skip-testing:SlashVibeTests/HostedDeviceTests"])

    def test_device_scope_uses_only_lists(self):
        lines = self.plan(scope="device")
        self.assertEqual(self.args(lines, "ARG_LOGIC"), [
            "-only-testing:SlashVibeLogicTests/AlphaDeviceTests",
            "-only-testing:SlashVibeLogicTests/BetaDeviceTests",
        ])
        self.assertEqual(self.args(lines, "ARG_HOSTED"),
                         ["-only-testing:SlashVibeTests/HostedDeviceTests"])

    def test_all_scope_passes_no_args(self):
        lines = self.plan(scope="all")
        self.assertEqual(self.args(lines, "ARG_LOGIC") + self.args(lines, "ARG_HOSTED"), [])
        self.assertEqual(self.value(lines, "RUN_LOGIC"), "1")

    def test_filter_overrides_scope_and_disables_empty_phases(self):
        lines = self.plan(scope="all", needles=["hostedgeneraltests"])
        self.assertEqual(self.value(lines, "RUN_LOGIC"), "0")
        self.assertEqual(self.value(lines, "RUN_HOSTED"), "1")
        self.assertEqual(self.args(lines, "ARG_HOSTED"),
                         ["-only-testing:SlashVibeTests/HostedGeneralTests"])

    def test_shards_partition_every_suite_exactly_once(self):
        for scope, total in (("all", 4), ("software", 2), ("device", 2)):
            shard_owns = []
            for index in range(3):
                lines = self.plan(scope=scope, shards=3, shard_index=index)
                self.assertEqual(self.value(lines, "RUN_HOSTED"), "0")
                if index == 2:
                    # Tail shard = skip complement: full enumeration − its own share (landing spot for implicit/nested suites).
                    all_ids = {f"SlashVibeLogicTests/{s}" for s in self._all_logic(scope)}
                    skipped = {a.removeprefix("-skip-testing:") for a in self.args(lines, "ARG_LOGIC")}
                    self.assertEqual(all_ids - skipped, set(self._shard_share(scope, total, index)))
                    shard_owns.extend(self._shard_share(scope, total, index))
                else:
                    shard_owns.extend(a.removeprefix("-only-testing:")
                                      for a in self.args(lines, "ARG_LOGIC"))
            self.assertEqual(
                sorted(shard_owns),
                sorted(f"SlashVibeLogicTests/{s}" for s in self._all_logic(scope)))

    def _all_logic(self, scope):
        ids = ["AlphaDeviceTests", "BetaDeviceTests", "DeltaTests", "GammaTests", "SomeHarness"]
        if scope == "device":
            return ["AlphaDeviceTests", "BetaDeviceTests"]
        if scope == "software":
            return ["DeltaTests", "GammaTests", "SomeHarness"]
        return ids

    def _shard_share(self, scope, total, index):
        return [f"SlashVibeLogicTests/{s}"
                for i, s in enumerate(self._all_logic(scope)) if i % 3 == index]

    def test_zero_match_filter_signals_failure(self):
        self.assertFalse(MODULE.emit_plan(self.repo, "all", 1, None, ["nope"]))


class CLITests(unittest.TestCase):
    def test_plan_cli_emits_tab_protocol(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(pathlib.Path(tmp))
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "plan", str(repo), "--scope", "software"],
                capture_output=True, text=True, check=True)
            lines = dict(l.split("\t", 1) for l in result.stdout.strip().splitlines())
            self.assertEqual(lines["RUN_LOGIC"], "1")
            self.assertEqual(lines["COUNT_LOGIC_DEVICE"], "2")
            self.assertEqual(lines["COUNT_HOSTED_DEVICE"], "1")

    def test_scan_file_replay_matches_fresh_scan(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(pathlib.Path(tmp))
            scan_path = pathlib.Path(tmp) / "scan.tsv"
            scan = subprocess.run(
                [sys.executable, str(SCRIPT), "scan", str(repo)],
                capture_output=True, text=True, check=True)
            scan_path.write_text(scan.stdout, encoding="utf-8")
            for extra in (["--scope", "all"], ["--scope", "software"],
                          ["--scope", "all", "--shards", "3", "--shard-index", "2"]):
                fresh = subprocess.run(
                    [sys.executable, str(SCRIPT), "plan", str(repo), *extra],
                    capture_output=True, text=True, check=True)
                replay = subprocess.run(
                    [sys.executable, str(SCRIPT), "plan", str(repo), *extra,
                     "--scan-file", str(scan_path)],
                    capture_output=True, text=True, check=True)
                self.assertEqual(replay.stdout, fresh.stdout)


if __name__ == "__main__":
    unittest.main()
