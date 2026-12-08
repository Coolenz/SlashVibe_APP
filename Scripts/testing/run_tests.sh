#!/bin/zsh

# Best practice for agent harnesses:
#   - Run with run_in_background=true and a timeout of several minutes (the
#     per-phase watchdog below kills hung builds). The harness is notified when
#     the script exits — that notification IS the completion signal.
#   - Do not run this in the foreground piped to `tail`: the script is quiet by
#     design (xcodebuild output goes to a temp log) and only prints the summary
#     at the end, so a foreground call looks frozen even while it is building.
#   - The first printed line names the live build log; read that file for
#     mid-run progress. --verbose prints the full log at the end; --keep-artifacts
#     retains the temp results dir and prints its path.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

usage() {
    print -r -- "Usage: ./Scripts/testing/run_tests.sh [software|device|all] [debug|release] [options]"
    print -r -- ""
    print -r -- "Options:"
    print -r -- "  --build-only        Run build-for-testing without executing tests."
    print -r -- "  --without-building  Run test-without-building from existing test products."
    print -r -- "  --filter STR        Dev loop: run only suites whose test file path"
    print -r -- "                        contains STR (comma-separated = any-of, case-"
    print -r -- "                        insensitive; matches file names too). Overrides"
    print -r -- "                        the software|device scope selection and always"
    print -r -- "                        runs serially. See --list for addressable areas."
    print -r -- "  --list              Print the test areas --filter can match, and exit."
    print -r -- "  --layer NAME        Run one test layer: unit (files flat in their feature"
    print -r -- "                        folder) or integration (files under Integration/)."
    print -r -- "                        Combines with the scope and with --filter. Default: both."
    print -r -- "  --shards N          The unit layer's logic phase as N concurrent shards:"
    print -r -- "                        build-for-testing once, the hostless integration"
    print -r -- "                        layer as one serial phase, then N"
    print -r -- "                        test-without-building child runs (default 6; 1 = serial)."
    print -r -- "                        Env: SLASHVIBE_TEST_SHARDS."
    print -r -- "                        xcodebuild's own parallel testing stays OFF"
    print -r -- "                        (-parallel-testing-enabled NO): it either hangs at"
    print -r -- "                        runner startup or re-executes tests (duplicate"
    print -r -- "                        0.000s failures) on this toolchain."
    print -r -- "  --isolated          Use the repo-local derived data (.build/xcode-derived-data)"
    print -r -- "                      instead of the shared default DerivedData (Xcode IDE's"
    print -r -- "                      cache). For reproducible / CI-style runs."
    print -r -- "  --keep-artifacts    Retain logs and xcresult even on success."
    print -r -- "  --verbose           Print the complete xcodebuild log after the run."
    print -r -- ""
    print -r -- "Each phase has a 600s hard timeout by default; set"
    print -r -- "SLASHVIBE_TEST_PHASE_TIMEOUT_SECONDS=0 to disable it."
    print -r -- ""
    print -r -- "Hang detection: SLASHVIBE_TEST_STALL_SECONDS (default 60, 0=off)"
    print -r -- "for per-test deadlocks once the test banner appeared; SLASHVIBE_TEST_"
    print -r -- "STARTUP_STALL_SECONDS (default 300) for runner-startup hangs before"
    print -r -- "any banner (log frozen, nothing compiling, no test process);"
    print -r -- "SLASHVIBE_TEST_STALL_KILL_GRACE (default 15, 0=report only) — a hit"
    print -r -- "writes stall-report.txt (suspect test / startup phase), a stderr"
    print -r -- "banner and a macOS notification (suspected hang), samples the stacks, then"
    print -r -- "terminates the run after the grace period."
    print -r -- ""
    print -r -- "Slow-test warning: leaf tests taking >= 30s are listed on stderr"
    print -r -- "after each phase (unit tests should stay fast). Tune with"
    print -r -- "SLASHVIBE_TEST_SLOW_TEST_SECONDS (0=off)."
    print -r -- ""
    print -r -- "Signing: a project that names no development team is signed ad-hoc for the test"
    print -r -- "run, so the app-hosted tests build; a project that names a team keeps its own settings."
    print -r -- "The choice is printed at startup."
    print -r -- ""
    print -r -- "Firmware screen: the scenarios that drive the simulated device's screen need"
    print -r -- "libSlashVibeFirmwareScreen.dylib, which the test host does not carry. When"
    print -r -- ".build/firmware-screen/ has it, it is handed to the hosted tests; without it those"
    print -r -- "scenarios are skipped with a reason, and --layer integration stops before running."
    print -r -- "Build it: ./Scripts/firmware-screen/build_firmware_screen.sh"
}

SCOPE="software"
BUILD_CONFIG="debug"
ACTION="test"
KEEP_ARTIFACTS="${SLASHVIBE_KEEP_TEST_ARTIFACTS:-0}"
VERBOSE=0
ISOLATED_CACHE=0
SHARDS="${SLASHVIBE_TEST_SHARDS:-6}"
SHARD_SPEC=""
FILTER=""
LAYER="all"
LIST_AREAS=0

while (($#)); do
    case "$1" in
        software|device|all)
            SCOPE="$1"
            ;;
        debug|Debug)
            BUILD_CONFIG="debug"
            ;;
        release|Release)
            BUILD_CONFIG="release"
            ;;
        --build-only)
            ACTION="build-for-testing"
            ;;
        --shards)
            if [[ ! "$2" =~ ^[0-9]+$ ]]; then
                print -u2 -r -- "error: --shards needs an integer, got: $2"
                exit 2
            fi
            SHARDS="$2"
            shift
            ;;
        --shard)
            # Internal flag: a single-shard child process dispatched by the parent shard process, not typed by the user
            if [[ -z "${SLASHVIBE_TEST_CHILD:-}" || ! "$2" =~ ^[0-9]+/[0-9]+$ ]]; then
                print -u2 -r -- "error: --shard k/N is an internal flag (set by the sharded parent run)"
                exit 2
            fi
            SHARD_SPEC="$2"
            shift
            ;;
        --without-building)
            ACTION="test-without-building"
            ;;
        --filter)
            if [[ -z "$2" ]]; then
                print -u2 -r -- "error: --filter needs a substring, e.g. --filter AgentMonitor"
                exit 2
            fi
            FILTER="$2"
            shift
            ;;
        --list)
            LIST_AREAS=1
            ;;
        --layer)
            case "$2" in
                unit|integration|all) ;;
                *)
                    print -u2 -r -- "error: --layer needs unit, integration or all, got: $2"
                    exit 2
                    ;;
            esac
            LAYER="$2"
            shift
            ;;
        --isolated)
            ISOLATED_CACHE=1
            ;;
        --keep-artifacts)
            KEEP_ARTIFACTS=1
            ;;
        --verbose)
            VERBOSE=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            print -u2 -r -- "Unknown argument: $1"
            usage >&2
            exit 2
            ;;
    esac
    shift
done

case "$BUILD_CONFIG" in
    debug)
        XCODE_CONFIGURATION="Debug"
        ;;
    release)
        XCODE_CONFIGURATION="Release"
        ;;
esac

if (( LIST_AREAS )); then
    print -r -- "Addressable test areas (--filter matches any substring of these paths):"
    find "$ROOT_DIR/Tests/SlashVibeLogicTests" "$ROOT_DIR/Tests/SlashVibeTests" \
        -type d -not -path "*/Support*" | sed "s|$ROOT_DIR/||" | sort
    print -r -- ""
    print -r -- "Example: ./Scripts/testing/run_tests.sh --filter AgentMonitor"
    exit 0
fi

PROJECT_PATH="$ROOT_DIR/SlashVibe.xcodeproj"
# Same cache policy as run_single_test.sh: by default share Xcode's default DerivedData (agents
# iterating at high frequency reuse the IDE's hot artifacts); --isolated uses an isolated in-repo cache (reproducible / CI scenario).
typeset -a DERIVED_DATA_ARGS
if [[ "$ISOLATED_CACHE" == "1" ]]; then
    DERIVED_DATA_PATH="$ROOT_DIR/.build/xcode-derived-data"
    DERIVED_DATA_ARGS=(-derivedDataPath "$DERIVED_DATA_PATH")
else
    DERIVED_DATA_PATH=""
    DERIVED_DATA_ARGS=()
fi
HOSTED_SCHEME="SlashVibe"
HOSTED_TEST_TARGET="SlashVibeTests"
LOGIC_SCHEME="SlashVibeLogicTests"
LOGIC_TEST_TARGET="SlashVibeLogicTests"

# Test builds have no team to sign with on a clean checkout; signing.zsh decides and names the choice
# (ad-hoc when the project names no team, the project's own settings otherwise).
source "$ROOT_DIR/Scripts/lib/signing.zsh"
set_test_signing_overrides "$PROJECT_PATH/project.pbxproj"
if [[ -z "${SLASHVIBE_TEST_CHILD:-}" ]]; then
    print -r -- "test signing: $TEST_SIGNING_DESCRIPTION"
fi

cd "$ROOT_DIR"

# Shard child processes only run tests: the parent process has already done the pre-checks and manifest assembly, so they are not repeated
if [[ -z "${SLASHVIBE_TEST_CHILD:-}" ]]; then
    # First run the layered import boundary check, to avoid introducing new cross-layer dependencies as we go
    "$ROOT_DIR/Scripts/checks/check-layer-boundaries.sh"

    # Then run the localization key coverage check: bidirectional validation of call-site keys <-> the xcstrings table
    "$ROOT_DIR/Scripts/checks/check_localization.sh"

    # Then run the single-file length check: non-blank, non-comment effective lines <= 400, exempting the Localization string tables
    "$ROOT_DIR/Scripts/checks/check_file_length.sh"

    # Then the agent onboarding criterion: no comparison of the agent by name in the monitoring path of the Application layer
    # (docs/modules/AgentMonitoring/design/data-plane.md "Onboarding criterion")
    "$ROOT_DIR/Scripts/checks/check_agent_onboarding.sh"

    # Test declarations per domain: a count for information, there is no quota (docs/architecture/testing.md "Running")
    "$ROOT_DIR/Scripts/checks/check_test_budget.sh" --report

    # Test placement: a flat (unit-layer) test file that uses what only the integration layer may use. And a test file that
    # polls on its own instead of waiting through eventuallyHolds. A finding in a folder held to a rule fails here; every
    # other folder is listed only (docs/architecture/testing.md "Writing a test", "Where tests and fixtures live")
    "$ROOT_DIR/Scripts/checks/check_test_placement.sh"

    # Documentation rules: docs/ against docs/governance.md (budget, skeleton, links) — report only until the report is clean
    "$ROOT_DIR/Scripts/checks/check_docs.sh" --report
fi

# Features does not hard-code font sizes; everything goes through the Typography semantic sizes
"$ROOT_DIR/Scripts/checks/check_design_tokens.sh"

RESULT_DIR="$(mktemp -d /tmp/sv-test-results.XXXXXX)"
RESULT_BUNDLE="$RESULT_DIR/sv.xcresult"
BUILD_LOG="$RESULT_DIR/build.log"
METRICS_FILE="$RESULT_DIR/metrics.tsv"
START_TS=$(date +%s)
XCODE_PID=""
WATCHDOG_PID=""
PHASE_MONITOR_PID=""
HOST_MARKER=""
XCODE_EXIT=0

TEST_RUN_LABEL="${SCOPE}-${XCODE_CONFIGURATION}-${ACTION}${FILTER:+-filtered}${LAYER:+-$LAYER}"
source "$ROOT_DIR/Scripts/lib/test-run-common.zsh"

# ── Unified suite selection exit point ──
# The scope / --layer / --filter / shard-slice -only/-skip arguments, phase switches, device suite counts, and
# the implicit @Suite check are produced by suite_selection.py: a single regex, keyed by type name (xcodebuild matches
# -only/-skip-testing against type names), one guard against a suite name inside another one, and a single sort (the determinism of
# shard slicing depends on it: a shard's share is taken over files, the largest first). The parent process scans once and writes
# suite-scan.tsv; itself and all
# shard child processes replay it via --scan-file (child processes rescan nothing). --filter replaces scope selection
# and forces serial execution; --layer keeps one layer (integration forces serial execution too); a single-shard child process takes --shard-index and only takes its own slice (the last slice uses a reverse
# skip fallback, so implicit/nested suites are never lost); the parent has already run build-for-testing, so child processes skip the build
# and execute directly.
typeset -a LOGIC_SCOPE_ARGS HOSTED_SCOPE_ARGS
SCAN_FILE="$RESULT_DIR/suite-scan.tsv"
if [[ -n "${SLASHVIBE_TEST_SCAN_FILE:-}" && -f "$SLASHVIBE_TEST_SCAN_FILE" ]]; then
    SCAN_FILE="$SLASHVIBE_TEST_SCAN_FILE"
else
    python3 "$ROOT_DIR/Scripts/testing/suite_selection.py" scan "$ROOT_DIR" > "$SCAN_FILE" || exit 2
    export SLASHVIBE_TEST_SCAN_FILE="$SCAN_FILE"
fi
typeset -a PLAN_ARGS
PLAN_ARGS=(--scope "$SCOPE" --layer "$LAYER" --scan-file "$SCAN_FILE")
[[ -n "$FILTER" ]] && PLAN_ARGS+=(--filter "$FILTER")
if [[ -n "$SHARD_SPEC" ]]; then
    SHARD_INDEX="${SHARD_SPEC%%/*}"
    SHARD_TOTAL="${SHARD_SPEC##*/}"
    PLAN_ARGS+=(--shards "$SHARD_TOTAL" --shard-index "$SHARD_INDEX")
fi
plan_out=$(python3 "$ROOT_DIR/Scripts/testing/suite_selection.py" plan "$ROOT_DIR" "${PLAN_ARGS[@]}") || {
    [[ -n "$FILTER" ]] && print -u2 -r -- "run with --list to see addressable areas"
    exit 2
}
typeset -i LOGIC_DEVICE_COUNT=0 HOSTED_DEVICE_COUNT=0
typeset -i HAS_LOGIC_RUN=1 HAS_HOSTED_RUN=1
typeset -a IMPLICIT_SUITE_FILES
while IFS=$'\t' read -r key value; do
    case "$key" in
        RUN_LOGIC)  HAS_LOGIC_RUN="$value" ;;
        RUN_HOSTED) HAS_HOSTED_RUN="$value" ;;
        ARG_LOGIC)  LOGIC_SCOPE_ARGS+=("$value") ;;
        ARG_HOSTED) HOSTED_SCOPE_ARGS+=("$value") ;;
        COUNT_LOGIC_DEVICE)  LOGIC_DEVICE_COUNT="$value" ;;
        COUNT_HOSTED_DEVICE) HOSTED_DEVICE_COUNT="$value" ;;
        IMPLICIT)   IMPLICIT_SUITE_FILES+=("$value") ;;
    esac
done <<< "$plan_out"

if [[ "$SCOPE" == "device" && $(( LOGIC_DEVICE_COUNT + HOSTED_DEVICE_COUNT )) -eq 0 ]]; then
    print -u2 -r -- "error: no device suites found (scope=$SCOPE layer=$LAYER needs them)"
    exit 1
fi
# A test file containing @Test must declare an explicit @Suite: scope filtering and sharding enumerate suite names from text,
# implicit suites (test-containing types without @Suite) are invisible to the scanner and can only fall into the skip-fallback slice.
if (( ${#IMPLICIT_SUITE_FILES[@]} )) && [[ -z "${SLASHVIBE_TEST_CHILD:-}" ]]; then
    print -u2 -r -- "error: files with @Test but no @Suite (suite not enumerable for scoping/sharding):"
    printf '  %s\n' "${IMPLICIT_SUITE_FILES[@]}" >&2
    exit 1
fi
if [[ -n "$FILTER" ]]; then
    SHARDS=1
fi
if [[ -n "$SHARD_SPEC" ]]; then
    ACTION="test-without-building"
fi

# The firmware rendering library is not part of the test host bundle. When it has been built (Scripts/firmware-screen/
# build_firmware_screen.sh), the hosted tests load it from outside the bundle and the scenarios that drive the simulated
# device's screen run; without it those scenarios are skipped with a reason. The integration layer is the layer that needs
# them: asked for as a whole, it stops here instead of reporting a pass without them.
FIRMWARE_SCREEN_LIBRARY="$ROOT_DIR/.build/firmware-screen/libSlashVibeFirmwareScreen.dylib"
FIRMWARE_SCREEN_LIBRARY_STATE="absent"
if [[ -f "$FIRMWARE_SCREEN_LIBRARY" ]]; then
    export TEST_RUNNER_SLASHVIBE_FIRMWARE_SCREEN_LIBRARY="$FIRMWARE_SCREEN_LIBRARY"
    FIRMWARE_SCREEN_LIBRARY_STATE="built"
fi
if [[ "$LAYER" == "integration" && -z "$FILTER" && "$FIRMWARE_SCREEN_LIBRARY_STATE" != "built" ]]; then
    print -u2 -r -- "error: the integration layer drives the simulated device's screen with libSlashVibeFirmwareScreen.dylib, which is not built."
    print -u2 -r -- "run: ./Scripts/firmware-screen/build_firmware_screen.sh"
    exit 1
fi
# Said before anything slow starts, so a missing library is known while there is still time to build it.
if [[ -z "${SLASHVIBE_TEST_CHILD:-}" ]]; then
    if [[ "$FIRMWARE_SCREEN_LIBRARY_STATE" == "built" ]]; then
        print -r -- "firmware screen: ready — $FIRMWARE_SCREEN_LIBRARY is handed to the hosted tests, so the simulated device's screen runs."
    else
        print -r -- "firmware screen: not ready — libSlashVibeFirmwareScreen.dylib is not built; the scenarios that drive the simulated device's screen are skipped."
        print -r -- "                  prepare it: ./Scripts/firmware-screen/build_firmware_screen.sh   (the first run needs network)"
    fi
fi

print -r -- "test run: scope=$SCOPE layer=$LAYER${FILTER:+ filter=$FILTER} config=$XCODE_CONFIGURATION action=$ACTION cache=$([[ -n "$DERIVED_DATA_PATH" ]] && print -r -- isolated || print -r -- shared)  live log: $BUILD_LOG"

typeset -a PHASE_LABELS
typeset -A PHASE_BUNDLES PHASE_LOGS PHASE_EXITS PHASE_HOST_READY PHASE_ELAPSED
XCODE_EXIT=0

if [[ -n "$SHARD_SPEC" ]]; then
    # A shard whose share is empty has its logic phase switched off: with no -only/-skip arguments xcodebuild would run every suite.
    if (( HAS_LOGIC_RUN )); then
        run_phase "logic-shard-${SHARD_INDEX}" "$LOGIC_SCHEME" "${LOGIC_SCOPE_ARGS[@]}"
    else
        print -r -- "[shard ${SHARD_INDEX}] no suites in this slice"
    fi
elif [[ "$SHARDS" -gt 1 && "$ACTION" == "test" && "$SCOPE" != "device" && "$LAYER" != "integration" ]]; then
    # Shard orchestration: build logic once -> the hostless integration layer as one serial phase -> N child processes run
    # the unit layer concurrently (each child carries the full watchdog / hang monitor / false-red recheck pipeline) -> the
    # hosted phase still runs serially (concurrent app hosts risk single-instance conflicts). xcodebuild's own parallelism
    # is unusable; see the usage --shards note.
    # The integration layer enters no shard: its suites bind sockets and own temporary directories. Its hostless half is the
    # serial phase before the shards, its hosted half the hosted phase, which is serial anyway.
    typeset -a integration_args
    if [[ "$LAYER" == "all" ]]; then
        integration_status=0
        integration_plan=$(python3 "$ROOT_DIR/Scripts/testing/suite_selection.py" plan "$ROOT_DIR" \
            --scope "$SCOPE" --layer integration --scan-file "$SCAN_FILE" 2>&1) || integration_status=$?
        if (( integration_status )); then
            if [[ "$integration_plan" == *"no integration-layer suites"* ]]; then
                # The scope holds no integration suite, so there is no phase to run: the planner's one answer that is not a fault.
                integration_plan=""
            else
                print -u2 -r -- "error: the plan of the hostless integration layer failed:"
                print -u2 -r -- "$integration_plan"
                exit 2
            fi
        fi
        while IFS=$'\t' read -r key value; do
            [[ "$key" == "ARG_LOGIC" ]] && integration_args+=("$value")
        done <<< "$integration_plan"
    fi
    record_metric "logic:shards" "started" "$(date +%s)"
    xcodebuild \
        -project "$PROJECT_PATH" \
        -scheme "$LOGIC_SCHEME" \
        -configuration "$XCODE_CONFIGURATION" \
        "${DERIVED_DATA_ARGS[@]}" \
        -destination 'platform=macOS' \
        -skipMacroValidation \
        -skipPackageUpdates \
        -parallel-testing-enabled NO \
        "${CODESIGN_OVERRIDE_ARGS[@]}" \
        build-for-testing -quiet > "$RESULT_DIR/logic-build.log" 2>&1 || {
            print -u2 -r -- "error: sharded logic build failed; last 40 lines:"
            tail -n 40 "$RESULT_DIR/logic-build.log" >&2
            exit 65
        }
    if (( ${#integration_args[@]} )); then
        run_phase "logic-integration" "$LOGIC_SCHEME" "${integration_args[@]}"
    fi
    typeset -a shard_pids shard_child_args
    # The shards take the unit layer only: the integration layer had its phase above, or was left out by --layer unit.
    shard_child_args=("$SCOPE" "$BUILD_CONFIG" --layer unit)
    if (( ISOLATED_CACHE )); then shard_child_args+=(--isolated); fi
    if (( KEEP_ARTIFACTS )); then shard_child_args+=(--keep-artifacts); fi
    if (( VERBOSE )); then shard_child_args+=(--verbose); fi
    for k in $(seq 0 $(( SHARDS - 1 ))); do
        SLASHVIBE_TEST_CHILD=1 "$0" "${shard_child_args[@]}" --shard "$k/$SHARDS" --without-building \
            > "$RESULT_DIR/shard-$k.log" 2>&1 &
        shard_pids+=($!)
        print -r -- "[shard $k] pid=${shard_pids[-1]}  log: $RESULT_DIR/shard-$k.log"
    done
    shard_fail=0
    for k in $(seq 0 $(( SHARDS - 1 ))); do
        if wait "${shard_pids[$(( k + 1 ))]}"; then
            shard_status="PASS"
        else
            shard_status="FAIL"
            shard_fail=1
        fi
        shard_headline=$(grep -m1 "leaf tests" "$RESULT_DIR/shard-$k.log" || true)
        print -r -- "[shard $k] $shard_status  ${shard_headline:-<no test-run summary>}"
        if [[ "$shard_status" == "FAIL" ]]; then
            # The child's own verdict: which tests failed, and the first issue of each. The tail below usually keeps only
            # xcodebuild's list of failing test names, which carries no reason.
            print -r -- "--- shard-$k failures ---"
            awk '/^FAILED:/{p=1; print; next} p && /^  X /{print; next} p{exit}' "$RESULT_DIR/shard-$k.log"
        fi
        if [[ "$shard_status" == "FAIL" || "$VERBOSE" == "1" ]]; then
            print -r -- "--- last 60 shard-$k lines ---"
            tail -n 60 "$RESULT_DIR/shard-$k.log"
        fi
    done
    record_metric "logic:shards" "finished" "$(date +%s)"
    if (( shard_fail )); then
        XCODE_EXIT=65
    fi
    # A layer can leave the hosted target with nothing to run; without arguments the phase would run every hosted suite.
    if (( HAS_HOSTED_RUN )); then
        run_phase "hosted" "$HOSTED_SCHEME" "${HOSTED_SCOPE_ARGS[@]}"
    fi
else
    if (( HAS_LOGIC_RUN )); then
        run_phase "logic" "$LOGIC_SCHEME" "${LOGIC_SCOPE_ARGS[@]}"
    fi
    if (( HAS_HOSTED_RUN )); then
        run_phase "hosted" "$HOSTED_SCHEME" "${HOSTED_SCOPE_ARGS[@]}"
    fi
fi

END_TS=$(date +%s)
ELAPSED=$(( END_TS - START_TS ))
for label in "${PHASE_LABELS[@]}"; do
    print
    print -r -- "[$label] scheme: $([[ "$label" == logic* ]] && print -r -- "$LOGIC_SCHEME" || print -r -- "$HOSTED_SCHEME")"
    if [[ "$ACTION" != "build-for-testing" && -d "${PHASE_BUNDLES[$label]}" ]]; then
        python3 "$ROOT_DIR/Scripts/testing/test_summary.py" "${PHASE_BUNDLES[$label]}" "${PHASE_LOGS[$label]}" || true
    fi
    print -r -- "action: $ACTION  host-process-seen: ${PHASE_HOST_READY[$label]}  elapsed: ${PHASE_ELAPSED[$label]}s  (xcodebuild exit: ${PHASE_EXITS[$label]})"

    if [[ "$VERBOSE" == "1" ]]; then
        print -r -- "--- complete $label xcodebuild log ---"
        cat "${PHASE_LOGS[$label]}"
    elif [[ "${PHASE_EXITS[$label]}" -ne 0 ]]; then
        # xcodebuild prints its own "** TEST SUCCEEDED **" / "** TEST FAILED **" verdict, but a Swift Testing run can record
        # issues while xcodebuild still reports success; the verdict is this script's (crosscheck_log_failures turns that case into 65).
        # Drop xcodebuild's line so the echoed log cannot contradict the exit status printed right above.
        print -r -- "--- last 80 $label xcodebuild log lines (xcodebuild's own verdict line removed; this script's verdict stands) ---"
        tail -n 80 "${PHASE_LOGS[$label]}" | grep -v '^\*\* TEST \(SUCCEEDED\|FAILED\) \*\*$' || true
    fi
done

if [[ -f "$RESULT_DIR/stall-report.txt" ]]; then
    print
    print -r -- "=== stall report (suspected hung test, possible deadlock) ==="
    cat "$RESULT_DIR/stall-report.txt"
    print -r -- "=== end stall report ==="
fi

print -r -- "scope: $SCOPE  logic_device_suites: $LOGIC_DEVICE_COUNT  hosted_device_suites: $HOSTED_DEVICE_COUNT  total elapsed: ${ELAPSED}s  (xcodebuild exit: $XCODE_EXIT)"
if (( XCODE_EXIT == 0 )); then
    print -r -- "** TEST PASSED ** (exit 0)"
else
    print -u2 -r -- "** TEST FAILED ** (exit $XCODE_EXIT)"
fi
exit "$XCODE_EXIT"
