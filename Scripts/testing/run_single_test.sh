#!/bin/zsh

# Run a single test identifier with parallel execution disabled.
#
# `xcodebuild test -only-testing:` under default parallel workers runs the same
# test on multiple workers and intermittently fails one with
# "test runner exited with code 0 before finishing" (a 0.000s worker startup
# race, not a test-logic failure). Pinning to serial execution makes single-test
# runs deterministic, which matters for agent-driven dev loops where every flaky
# failure has to be re-diagnosed from scratch.
#
# Best practice for agent harnesses:
#   - Run with run_in_background=true and a timeout of several minutes (the
#     watchdog below kills hung builds). The harness is notified when the script
#     exits — that notification IS the completion signal.
#   - Do not run this in the foreground piped to `tail`: the script is quiet by
#     design (xcodebuild output goes to a temp log) and only prints the summary
#     at the end, so a foreground call looks frozen even while it is building.
#   - The first printed line names the live build log; read that file for
#     mid-run progress. --verbose prints the full log at the end; --keep-artifacts
#     retains the temp results dir and prints its path.
#
# Usage:
#   ./Scripts/testing/run_single_test.sh [--without-building] <TestIdentifier>
#   ./Scripts/testing/run_single_test.sh --build-only [--logic|--hosted]
# Example:
#   ./Scripts/testing/run_single_test.sh SlashVibeTests/AgentMonitorCoordinatorSnapshotTests/collectorStartupBatchPublishesSinglePresentationSnapshot

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

usage() {
    print -r -- "Usage: ./Scripts/testing/run_single_test.sh [options] <TestIdentifier>"
    print -r -- ""
    print -r -- "Options:"
    print -r -- "  --build-only        Run build-for-testing without executing a test."
    print -r -- "  --without-building  Run test-without-building from existing test products."
    print -r -- "  --logic             Select the hostless scheme for --build-only."
    print -r -- "  --hosted            Select the app-hosted scheme for --build-only."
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
    print -r -- "for per-test deadlocks; SLASHVIBE_TEST_STARTUP_STALL_SECONDS"
    print -r -- "(default 300) for runner-startup hangs; SLASHVIBE_TEST_STALL_KILL_GRACE"
    print -r -- "(default 15, 0=report only). A hit writes stall-report.txt, a stderr"
    print -r -- "banner and a macOS notification (suspected hang), then terminates the run"
    print -r -- "after the grace period."
    print -r -- ""
    print -r -- "Slow-test warning: leaf tests taking >= 30s are listed on stderr"
    print -r -- "after the run (unit tests should stay fast). Tune with"
    print -r -- "SLASHVIBE_TEST_SLOW_TEST_SECONDS (0=off)."
    print -r -- ""
    print -r -- "Failure cross-check: if the raw test log contains ✘ lines while"
    print -r -- "xcodebuild reports success (result bundle lost failure events), the"
    print -r -- "run exits 65 instead of 0."
}

ACTION="test"
KEEP_ARTIFACTS="${SLASHVIBE_KEEP_TEST_ARTIFACTS:-0}"
VERBOSE=0
TEST_ID=""
SCHEME_NAME=""
REQUESTED_SCHEME=""
ISOLATED_CACHE=0

while (($#)); do
    case "$1" in
        --build-only)
            ACTION="build-for-testing"
            ;;
        --without-building)
            ACTION="test-without-building"
            ;;
        --logic)
            REQUESTED_SCHEME="SlashVibeLogicTests"
            ;;
        --hosted)
            REQUESTED_SCHEME="SlashVibe"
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
            if [[ -n "$TEST_ID" ]]; then
                print -u2 -r -- "Expected one test identifier, got: $1"
                usage >&2
                exit 2
            fi
            TEST_ID="$1"
            ;;
    esac
    shift
done

if [[ "$ACTION" != "build-for-testing" && -z "$TEST_ID" ]]; then
    print -u2 -r -- "Missing test identifier."
    usage >&2
    exit 2
fi

if [[ -n "$TEST_ID" ]]; then
    if [[ "$TEST_ID" == "SlashVibeLogicTests" || "$TEST_ID" == SlashVibeLogicTests/* ]]; then
        SCHEME_NAME="SlashVibeLogicTests"
    else
        SCHEME_NAME="SlashVibe"
    fi
    if [[ -n "$REQUESTED_SCHEME" && "$REQUESTED_SCHEME" != "$SCHEME_NAME" ]]; then
        print -u2 -r -- "The test identifier and requested scheme disagree."
        exit 2
    fi
else
    SCHEME_NAME="${REQUESTED_SCHEME:-SlashVibe}"
fi

RESULT_DIR="$(mktemp -d /tmp/sv-single-test.XXXXXX)"
RESULT_BUNDLE="$RESULT_DIR/sv.xcresult"
BUILD_LOG="$RESULT_DIR/build.log"
METRICS_FILE="$RESULT_DIR/metrics.tsv"
START_TS=$(date +%s)
XCODE_PID=""
WATCHDOG_PID=""
PHASE_MONITOR_PID=""
HOST_MARKER=""
XCODE_EXIT=0

PROJECT_PATH="$ROOT_DIR/SlashVibe.xcodeproj"
HOSTED_SCHEME="SlashVibe"
XCODE_CONFIGURATION="Debug"
# Cache policy: by default share Xcode's default DerivedData (the same hot cache as the IDE — agents iterating at high frequency
# reuse the artifacts the IDE already built, and vice versa); --isolated uses an isolated in-repo cache (reproducible /
# CI scenario). An empty DERIVED_DATA_PATH means the shared default cache; the host-watcher side matches by
# "DerivedData location AND app suffix" and does not depend on this path.
typeset -a DERIVED_DATA_ARGS
if [[ "$ISOLATED_CACHE" == "1" ]]; then
    DERIVED_DATA_PATH="$ROOT_DIR/.build/xcode-derived-data"
    DERIVED_DATA_ARGS=(-derivedDataPath "$DERIVED_DATA_PATH")
else
    DERIVED_DATA_PATH=""
    DERIVED_DATA_ARGS=()
fi
# Test builds have no team to sign with on a clean checkout; signing.zsh decides and names the choice,
# the same way run_tests.sh does (ad-hoc when the project names no team).
source "$ROOT_DIR/Scripts/lib/signing.zsh"
set_test_signing_overrides "$PROJECT_PATH/project.pbxproj"
typeset -a PHASE_LABELS
typeset -A PHASE_BUNDLES PHASE_LOGS PHASE_EXITS PHASE_HOST_READY PHASE_ELAPSED
TEST_RUN_LABEL="single-${ACTION}"
# The firmware rendering library is not part of the test host bundle: when it has been built, the hosted test loads it from
# outside the bundle, the same hand-over as run_tests.sh.
FIRMWARE_SCREEN_LIBRARY="$ROOT_DIR/.build/firmware-screen/libSlashVibeFirmwareScreen.dylib"
if [[ -f "$FIRMWARE_SCREEN_LIBRARY" ]]; then
    export TEST_RUNNER_SLASHVIBE_FIRMWARE_SCREEN_LIBRARY="$FIRMWARE_SCREEN_LIBRARY"
fi
source "$ROOT_DIR/Scripts/lib/test-run-common.zsh"

print -r -- "test signing: $TEST_SIGNING_DESCRIPTION"
print -r -- "test run: scheme=$SCHEME_NAME config=$XCODE_CONFIGURATION action=$ACTION test=${TEST_ID:-all} cache=$([[ -n "$DERIVED_DATA_PATH" ]] && print -r -- isolated || print -r -- shared)  live log: $BUILD_LOG"

record_metric "$ACTION" "started" "$(date +%s)"
typeset -a SINGLE_TEST_ARGS
if [[ "$ACTION" != "build-for-testing" ]]; then
    SINGLE_TEST_ARGS=("-only-testing:$TEST_ID")
fi
run_phase "single" "$SCHEME_NAME" "${SINGLE_TEST_ARGS[@]}"
record_metric "$ACTION" "finished" "$(date +%s)"

END_TS=$(date +%s)
ELAPSED=$(( END_TS - START_TS ))

print
# A build failure also leaves zero leaf tests; it must keep xcodebuild's exit status and show the compile error
# instead of being reported as a wrong identifier (the diagnostics only exist in the retained log otherwise).
if [[ "$ACTION" != "build-for-testing" && "$XCODE_EXIT" -ne 0 ]]; then
    # Compile and signing errors sit well above the tail of a build log; surface them first so they are not buried in build noise.
    compile_errors=$(grep -E '\.swift:[0-9]+:[0-9]+: error:|error: Signing for|error: .*requires a development team' \
        "${PHASE_LOGS[single]}" | head -n 20 || true)
    if [[ -n "$compile_errors" ]]; then
        print -r -- "--- compile / signing errors ---"
        print -r -- "$compile_errors"
    fi
    print -r -- "--- last 80 xcodebuild log lines (xcodebuild's own verdict line removed; this script's verdict stands) ---"
    tail -n 80 "${PHASE_LOGS[single]}" | grep -v '^\*\* TEST \(SUCCEEDED\|FAILED\) \*\*$' || true
    print -u2 -r -- "** TEST FAILED ** (exit $XCODE_EXIT)"
    exit "$XCODE_EXIT"
fi
if [[ "$ACTION" != "build-for-testing" && -d "${PHASE_BUNDLES[single]}" ]]; then
    # --expect checks the identifier against the executed tests: a wrong one leaves only the empty `.xctest` container
    # as a leaf, so a leaf count alone would read that as "ran one" and pass.
    # The exit status is read right after the substitution: `|| status=$?` inside it would assign in the subshell only.
    # errexit is off for that one call; a non-zero status here is the verdict this block acts on, not a script failure.
    set +e
    summary="$(python3 "$ROOT_DIR/Scripts/testing/test_summary.py" "${PHASE_BUNDLES[single]}" "${PHASE_LOGS[single]}" --expect "$TEST_ID")"
    summary_status=$?
    set -e
    print -r -- "$summary"
    if (( summary_status == 3 )); then
        print -u2 -r -- "error: '$TEST_ID' matched no tests; a wrong identifier exits 0 and looks like a pass"
        print -u2 -r -- "hint: the identifier is <Target>/<Suite>/<test> and carries no parentheses, e.g. SlashVibeLogicTests/SomeTests/someTest"
        exit 2
    fi
fi
print -r -- "scheme: $SCHEME_NAME  action: $ACTION  test: ${TEST_ID:-all}  host-process-seen: ${PHASE_HOST_READY[single]:-not-observed}  elapsed: ${ELAPSED}s  (xcodebuild exit: $XCODE_EXIT)"

if [[ "$VERBOSE" == "1" ]]; then
    print -r -- "--- complete xcodebuild log ---"
    cat "${PHASE_LOGS[single]}"
fi
if (( XCODE_EXIT == 0 )); then
    print -r -- "** TEST PASSED ** (exit 0)"
else
    print -u2 -r -- "** TEST FAILED ** (exit $XCODE_EXIT)"
fi
exit "$XCODE_EXIT"
