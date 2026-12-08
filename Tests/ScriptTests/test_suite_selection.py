import contextlib
import importlib.util
import io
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

    # A suite is addressed by its type name: a display name that is no part of the type name would match nothing in
    # xcodebuild, and the suite would never run.
    def test_a_suite_is_listed_under_its_type_name_whatever_its_display_name(self):
        write(self.repo / "Tests/SlashVibeLogicTests/General/NamedTests.swift",
              '@Suite("Friendly name") struct NamedTests { @Test func n() {} }')
        suites, _ = MODULE.scan_repo(self.repo)
        self.assertEqual(["NamedTests"], [s["id"] for s in suites if s["path"].endswith("NamedTests.swift")])

    def test_scan_rejects_a_suite_name_inside_another(self):
        write(self.repo / "Tests/SlashVibeLogicTests/General/ExtraGammaTests.swift",
              "@Suite struct ExtraGammaTests { @Test func m() {} }")
        err = io.StringIO()
        with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as ctx:
            MODULE.scan_repo(self.repo)
        self.assertEqual(1, ctx.exception.code)
        self.assertIn("('GammaTests', 'ExtraGammaTests')", err.getvalue())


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

    def test_the_suites_of_one_file_run_in_one_shard(self):
        # xcodebuild runs a file's every suite when it is given the name of the suite the file is named after, so a file split
        # between two shards would have its other suites run twice.
        write(self.repo / "Tests/SlashVibeLogicTests/General/EpsilonTests.swift",
              "@Suite struct EpsilonTests { @Test func j() {} }\n"
              "@Suite struct ZetaTests { @Test func k() {} }")
        every = set(self._all_logic("software")) | {"EpsilonTests", "ZetaTests"}
        shard_of = {}
        for index in range(3):
            lines = self.plan(scope="software", shards=3, shard_index=index)
            args = self.args(lines, "ARG_LOGIC")
            if index == 2:
                skipped = {a.removeprefix("-skip-testing:").split("/")[-1] for a in args}
                owned = every - skipped
            else:
                owned = {a.removeprefix("-only-testing:").split("/")[-1] for a in args}
            for suite in owned:
                self.assertNotIn(suite, shard_of, f"{suite} is owned by shard {shard_of.get(suite)} and by shard {index}")
                shard_of[suite] = index
        self.assertEqual(set(shard_of), every)
        self.assertEqual(shard_of["EpsilonTests"], shard_of["ZetaTests"])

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
        # A share is a share of files, the largest first, dealt round-robin.
        folder = lambda suite: "Device" if suite.endswith("DeviceTests") else "General"
        files = sorted((f"Tests/SlashVibeLogicTests/{folder(s)}/{s}.swift" for s in self._all_logic(scope)),
                       key=lambda path: (-MODULE.file_size(self.repo / path), path))
        return [f"SlashVibeLogicTests/{pathlib.Path(path).stem}"
                for i, path in enumerate(files) if i % 3 == index]

    def test_the_largest_files_are_dealt_to_different_shards(self):
        # One shard sets the run's time, so the files with the most in them are spread over the shards instead of meeting in one.
        for name, padding in (("LargeTests", 900), ("MediumTests", 600), ("SmallTests", 300)):
            write(self.repo / f"Tests/SlashVibeLogicTests/General/{name}.swift",
                  "@Suite struct {} {{ @Test func t() {{}} }}\n".format(name) + "// {}\n".format("x" * padding))
        shard_of = {}
        weighed = {"LargeTests", "MediumTests", "SmallTests"}
        for index in range(3):
            lines = self.plan(scope="all", shards=3, shard_index=index)
            args = self.args(lines, "ARG_LOGIC")
            if index == 2:
                skipped = {a.removeprefix("-skip-testing:").split("/")[-1] for a in args}
                owned = weighed - skipped
            else:
                owned = {a.removeprefix("-only-testing:").split("/")[-1] for a in args} & weighed
            for suite in owned:
                shard_of[suite] = index
        self.assertEqual(sorted(shard_of), ["LargeTests", "MediumTests", "SmallTests"])
        self.assertEqual(len(set(shard_of.values())), 3)

    def test_zero_match_filter_signals_failure(self):
        self.assertFalse(MODULE.emit_plan(self.repo, "all", 1, None, ["nope"]))


def add_integration_suites(repo: pathlib.Path) -> pathlib.Path:
    # A file under an `Integration/` folder is the integration layer, whatever target or scope folder holds it.
    write(repo / "Tests/SlashVibeLogicTests/General/Integration/LogicFlowTests.swift",
          "@Suite struct LogicFlowTests { @Test func j() {} }")
    write(repo / "Tests/SlashVibeLogicTests/Device/Integration/DeviceFlowTests.swift",
          "@Suite struct DeviceFlowTests { @Test func k() {} }")
    write(repo / "Tests/SlashVibeTests/General/Integration/HostedFlowTests.swift",
          "@Suite struct HostedFlowTests { @Test func l() {} }")
    write(repo / "Tests/SlashVibeTests/Device/Integration/HostedBoardFlowTests.swift",
          "@Suite struct HostedBoardFlowTests { @Test func m() {} }")
    return repo


class LayerTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.repo = add_integration_suites(make_repo(pathlib.Path(self._tmp.name)))
        self.plan = lambda **kw: MODULE.plan(self.repo, kw.pop("scope"), kw.pop("shards", 1),
                                             kw.pop("shard_index", None), kw.pop("needles", []),
                                             layer=kw.pop("layer", "all"))
        self.args = lambda lines, key: [v for k, v in lines if k == key]
        self.value = lambda lines, key: dict(lines)[key]

    def tearDown(self):
        self._tmp.cleanup()

    def test_integration_layer_is_an_explicit_list(self):
        lines = self.plan(scope="software", layer="integration")
        self.assertEqual(self.args(lines, "ARG_LOGIC"), ["-only-testing:SlashVibeLogicTests/LogicFlowTests"])
        self.assertEqual(self.args(lines, "ARG_HOSTED"), ["-only-testing:SlashVibeTests/HostedFlowTests"])
        # The device counts describe the selected layer whatever the scope, as they do without a layer.
        self.assertEqual(self.value(lines, "COUNT_LOGIC_DEVICE"), "1")

    def test_integration_layer_inside_the_device_scope_switches_off_the_empty_phase(self):
        # Without a hosted suite in the device scope's integration layer that phase has nothing to run.
        (self.repo / "Tests/SlashVibeTests/Device/Integration/HostedBoardFlowTests.swift").unlink()
        lines = self.plan(scope="device", layer="integration")
        self.assertEqual(self.args(lines, "ARG_LOGIC"), ["-only-testing:SlashVibeLogicTests/DeviceFlowTests"])
        self.assertEqual(self.value(lines, "RUN_HOSTED"), "0")
        self.assertEqual(self.args(lines, "ARG_HOSTED"), [])

    # The hosted side of the software scope leaves the device suites out by name. The names came from the selected
    # layer only, so a device suite of the integration layer was left in and `software --layer unit` ran it.
    def test_software_scope_skips_the_hosted_device_suites_of_every_layer(self):
        for layer in ("unit", "all"):
            hosted = self.args(self.plan(scope="software", layer=layer), "ARG_HOSTED")
            self.assertIn("-skip-testing:SlashVibeTests/HostedBoardFlowTests", hosted)
            self.assertIn("-skip-testing:SlashVibeTests/HostedDeviceTests", hosted)
        # The device scope runs that suite in its own layer.
        hosted = self.args(self.plan(scope="device", layer="integration"), "ARG_HOSTED")
        self.assertEqual(hosted, ["-only-testing:SlashVibeTests/HostedBoardFlowTests"])

    def test_unit_layer_skips_integration_by_name_and_keeps_each_scopes_shape(self):
        lines = self.plan(scope="all", layer="unit")
        self.assertEqual(self.args(lines, "ARG_LOGIC"), [
            "-skip-testing:SlashVibeLogicTests/DeviceFlowTests",
            "-skip-testing:SlashVibeLogicTests/LogicFlowTests",
        ])
        self.assertEqual(self.args(lines, "ARG_HOSTED"), [
            "-skip-testing:SlashVibeTests/HostedBoardFlowTests",
            "-skip-testing:SlashVibeTests/HostedFlowTests",
        ])
        lines = self.plan(scope="software", layer="unit")
        self.assertEqual(self.args(lines, "ARG_LOGIC"), [
            "-only-testing:SlashVibeLogicTests/DeltaTests",
            "-only-testing:SlashVibeLogicTests/GammaTests",
            "-only-testing:SlashVibeLogicTests/SomeHarness",
        ])
        self.assertEqual(self.args(lines, "ARG_HOSTED"), [
            "-skip-testing:SlashVibeTests/HostedBoardFlowTests",
            "-skip-testing:SlashVibeTests/HostedDeviceTests",
            "-skip-testing:SlashVibeTests/HostedFlowTests",
        ])
        # Without a layer the plan is the one it always was: scope all passes no arguments.
        lines = self.plan(scope="all")
        self.assertEqual(self.args(lines, "ARG_LOGIC") + self.args(lines, "ARG_HOSTED"), [])

    def test_layer_combines_with_filter(self):
        lines = self.plan(scope="all", layer="integration", needles=["general"])
        self.assertEqual(self.args(lines, "ARG_LOGIC"), ["-only-testing:SlashVibeLogicTests/LogicFlowTests"])
        self.assertEqual(self.args(lines, "ARG_HOSTED"), ["-only-testing:SlashVibeTests/HostedFlowTests"])

    def test_integration_layer_with_no_suites_is_an_error_and_the_unit_layer_is_not(self):
        with tempfile.TemporaryDirectory() as tmp:
            plain = make_repo(pathlib.Path(tmp))
            self.assertFalse(MODULE.emit_plan(plain, "software", 1, None, [], None, "integration"))
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertTrue(MODULE.emit_plan(plain, "all", 1, None, [], None, "unit"))

    def test_shards_run_each_integration_suite_once_and_skip_the_other_layer(self):
        owned = []
        for index in range(3):
            lines = self.plan(scope="software", layer="integration", shards=3, shard_index=index)
            logic = self.args(lines, "ARG_LOGIC")
            if index == 1:
                # One integration suite for three shards: the empty share runs no logic phase, because no arguments
                # would mean "run every suite" to xcodebuild.
                self.assertEqual(self.value(lines, "RUN_LOGIC"), "0")
                self.assertEqual(logic, [])
                continue
            owned.extend(a.removeprefix("-only-testing:") for a in logic if a.startswith("-only-testing:"))
            if index == 2:
                # The tail shard skips everything but its own share, the unit layer included.
                skipped = {a.removeprefix("-skip-testing:") for a in logic if a.startswith("-skip-testing:")}
                self.assertIn("SlashVibeLogicTests/GammaTests", skipped)
                self.assertIn("SlashVibeLogicTests/LogicFlowTests", skipped)
        self.assertEqual(owned, ["SlashVibeLogicTests/LogicFlowTests"])

    def test_unit_layer_shards_keep_integration_out_of_the_catch_all_shard(self):
        tail = self.plan(scope="software", layer="unit", shards=3, shard_index=2)
        skipped = {a.removeprefix("-skip-testing:") for a in self.args(tail, "ARG_LOGIC")}
        self.assertIn("SlashVibeLogicTests/LogicFlowTests", skipped)
        self.assertIn("SlashVibeLogicTests/DeviceFlowTests", skipped)
        # The catch-all shard still owns a share of the unit layer.
        self.assertTrue({"SlashVibeLogicTests/DeltaTests", "SlashVibeLogicTests/GammaTests",
                         "SlashVibeLogicTests/SomeHarness"} - skipped)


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

    def test_plan_cli_takes_the_layer_and_rejects_an_unknown_one(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = add_integration_suites(make_repo(pathlib.Path(tmp)))
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "plan", str(repo), "--scope", "software", "--layer", "integration"],
                capture_output=True, text=True, check=True)
            self.assertIn("ARG_LOGIC\t-only-testing:SlashVibeLogicTests/LogicFlowTests", result.stdout)
            rejected = subprocess.run(
                [sys.executable, str(SCRIPT), "plan", str(repo), "--scope", "software", "--layer", "e2e"],
                capture_output=True, text=True)
            self.assertEqual(rejected.returncode, 2)
            empty = subprocess.run(
                [sys.executable, str(SCRIPT), "plan", str(make_repo(pathlib.Path(tmp) / "plain")),
                 "--scope", "software", "--layer", "integration"],
                capture_output=True, text=True)
            self.assertEqual(empty.returncode, 2)
            self.assertIn("no integration-layer suites", empty.stderr)

    def test_scan_file_replay_matches_fresh_scan(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = add_integration_suites(make_repo(pathlib.Path(tmp)))
            scan_path = pathlib.Path(tmp) / "scan.tsv"
            scan = subprocess.run(
                [sys.executable, str(SCRIPT), "scan", str(repo)],
                capture_output=True, text=True, check=True)
            scan_path.write_text(scan.stdout, encoding="utf-8")
            for extra in (["--scope", "all"], ["--scope", "software"],
                          ["--scope", "all", "--shards", "3", "--shard-index", "2"],
                          ["--scope", "all", "--layer", "unit"],
                          ["--scope", "software", "--layer", "integration", "--shards", "3", "--shard-index", "2"]):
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
