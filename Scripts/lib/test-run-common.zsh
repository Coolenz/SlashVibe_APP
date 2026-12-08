# Shared test-run infrastructure for run_tests.sh and run_single_test.sh.
#
# Sourced by both scripts after argument parsing and result-dir setup. Callers
# must define before any function is invoked:
#   ROOT_DIR PROJECT_PATH RESULT_DIR METRICS_FILE KEEP_ARTIFACTS TEST_RUN_LABEL ACTION
#   DERIVED_DATA_PATH DERIVED_DATA_ARGS XCODE_CONFIGURATION HOSTED_SCHEME
#   CODESIGN_OVERRIDE_ARGS
#   XCODE_PID WATCHDOG_PID PHASE_MONITOR_PID HOST_MARKER
#   PHASE_LABELS PHASE_BUNDLES PHASE_LOGS PHASE_EXITS PHASE_HOST_READY PHASE_ELAPSED
# (the PID variables start empty and are filled by the callers and
# start_watchdog; the PHASE registries are appended by run_phase).
# DERIVED_DATA_PATH is empty when the caller runs against the shared default
# DerivedData (no -derivedDataPath passed); it is the repo-local cache path
# only under --isolated.
#
# Everything here is quiet on purpose: the test-run scripts print nothing until
# the phase ends, so a foreground pipe looks frozen while xcodebuild runs.
# Harnesses should run the scripts in the background and treat the exit
# notification as the completion signal; the first printed line names the live
# log for mid-run progress. See the header comments in the callers.

record_metric() {
    print -r -- "$1"$'\t'"$2"$'\t'"$3" >> "$METRICS_FILE"
}

capture_runtime_diagnostics() {
    local reason="$1"
    print -r -- "$reason" > "$RESULT_DIR/diagnostic-reason.txt"
    ps -axo pid,ppid,pgid,etime,time,%cpu,command > "$RESULT_DIR/processes.txt" 2>&1 || true
    if [[ -n "$XCODE_PID" ]] && kill -0 "$XCODE_PID" 2>/dev/null; then
        sample "$XCODE_PID" 1 1 -file "$RESULT_DIR/xcodebuild.sample.txt" >/dev/null 2>&1 || true
    fi
    /usr/bin/log show --last 2m --style compact \
        --predicate 'subsystem == "com.slashvibe.desktop"' \
        > "$RESULT_DIR/slashvibe-unified.log" 2>&1 || true
}

stop_watchdog() {
    if [[ -n "$WATCHDOG_PID" ]]; then
        # First reap the subshell's sleep child process: killing the subshell orphans sleep (reparented to init),
        # and killing only the subshell leaves a stray sleep process; pkill -P hits its children while the subshell is still alive.
        pkill -P "$WATCHDOG_PID" 2>/dev/null || true
        kill "$WATCHDOG_PID" 2>/dev/null || true
        wait "$WATCHDOG_PID" 2>/dev/null || true
        WATCHDOG_PID=""
    fi
    return 0
}

stop_phase_monitor() {
    if [[ -n "$PHASE_MONITOR_PID" ]]; then
        # First reap the subshell's child processes: kill orphans its children (reparented to init), and killing alone
        # leaves strays; pkill -P hits the child processes while it is still alive.
        pkill -P "$PHASE_MONITOR_PID" 2>/dev/null || true
        kill "$PHASE_MONITOR_PID" 2>/dev/null || true
        wait "$PHASE_MONITOR_PID" 2>/dev/null || true
        PHASE_MONITOR_PID=""
    fi
    return 0
}

# ── Phase health monitoring ──
# phase_monitor.py is one process with two jobs: hang detection (startup phase + per-case two-state; for semantics and
# thresholds see its file header) and the hosted host-ready marker. Compilers, test runners and test processes are matched inside
# xcodebuild's own process tree, so another test run on the machine counts for nothing. Xcode launches the hosted host out of band
# (ppid=1), outside that tree: the host is told from another run's by the path of this run's build products, which the monitor takes
# from DERIVED_DATA_PATH or from the folder Xcode keeps PROJECT_PATH's shared build in. Inherited behavior: stall-report.txt + stderr banner + macOS notification
# + stack sampling + termination after grace; heartbeat and exit reason are written to monitor-heartbeat/monitor-exit.txt.
# Thresholds: SLASHVIBE_TEST_STALL_SECONDS (default 60, 0=off),
#       SLASHVIBE_TEST_STARTUP_STALL_SECONDS (default 300; must fit quiet log-free stretches such as package resolution),
#       SLASHVIBE_TEST_STALL_KILL_GRACE (default 15; 0=report only, do not kill).
start_phase_monitor() {
    local scheme="$1"
    local marker="$2"
    local build_log="$3"
    PHASE_MONITOR_PID=""
    [[ "$ACTION" != "build-for-testing" ]] || return 0

    local stall_seconds="${SLASHVIBE_TEST_STALL_SECONDS:-60}"
    local startup_seconds="${SLASHVIBE_TEST_STARTUP_STALL_SECONDS:-300}"
    local kill_grace="${SLASHVIBE_TEST_STALL_KILL_GRACE:-15}"
    local knob
    for knob in "$stall_seconds" "$startup_seconds" "$kill_grace"; do
        [[ "$knob" == <-> ]] || {
            print -u2 -r -- "stall knobs must be non-negative integers"
            exit 2
        }
    done
    (( stall_seconds > 0 || startup_seconds > 0 )) || return 0

    local -a monitor_args
    monitor_args=(
        "$ROOT_DIR/Scripts/testing/phase_monitor.py"
        --root-pid "$XCODE_PID"
        --log "$build_log"
        --out-dir "$RESULT_DIR"
        --stall-seconds "$stall_seconds"
        --startup-stall-seconds "$startup_seconds"
        --kill-grace "$kill_grace"
        --project-path "$PROJECT_PATH"
    )
    # Under --isolated the build products are where the caller put them; with the shared cache the monitor finds the folder itself.
    [[ -z "$DERIVED_DATA_PATH" ]] || monitor_args+=(--derived-data-path "$DERIVED_DATA_PATH")
    HOST_MARKER=""
    if [[ "$scheme" == "$HOSTED_SCHEME" ]]; then
        HOST_MARKER="$marker"
        monitor_args+=(--host-marker "$marker")
    fi
    # stderr is inherited from the script (the hang banner must reach the caller directly); stdin is cut off.
    python3 "${monitor_args[@]}" < /dev/null >&2 2>&1 &
    PHASE_MONITOR_PID=$!
}

# Full lifecycle of a single xcodebuild phase: start the group process (setsid lets the watchdog and monitor
# terminate the whole group) → health monitoring → hard-timeout watchdog → wait → false-red recheck; artifacts and timing
# go into the PHASE_* registry for the caller to summarize. Extra xcodebuild arguments (-only/-skip
# -testing, etc.) are passed through unchanged.
run_phase() {
    local label="$1"
    local scheme="$2"
    shift 2
    local result_bundle="$RESULT_DIR/${label}.xcresult"
    local build_log="$RESULT_DIR/${label}.log"
    local marker="$RESULT_DIR/${label}-test-host-ready"
    local phase_started
    local phase_ended
    local phase_exit
    local host_ready="not-observed"
    typeset -a xcode_args

    phase_started=$(date +%s)
    xcode_args=(
        xcodebuild
        -project "$PROJECT_PATH"
        -scheme "$scheme"
        -configuration "$XCODE_CONFIGURATION"
        "${DERIVED_DATA_ARGS[@]}"
        -destination 'platform=macOS'
        -skipMacroValidation
        -skipPackageUpdates
        -parallel-testing-enabled NO
        "${CODESIGN_OVERRIDE_ARGS[@]}"
    )
    # -quiet swallows the per-case progress lines too; the output of the test execution phase goes only to the log file (script
    # stdout unchanged), and per-case hang monitoring relies on these lines to name the hung case. Pure build phases stay quiet.
    if [[ "$ACTION" == "build-for-testing" ]]; then
        xcode_args+=(-quiet)
    fi
    if [[ "$ACTION" != "build-for-testing" ]]; then
        xcode_args+=(
            -resultBundlePath "$result_bundle"
            "$@"
        )
    fi
    xcode_args+=("$ACTION")

    PHASE_LABELS+=("$label")
    PHASE_BUNDLES[$label]="$result_bundle"
    PHASE_LOGS[$label]="$build_log"
    record_metric "$label:$ACTION" "started" "$phase_started"

    python3 -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
        "${xcode_args[@]}" < /dev/null > "$build_log" 2>&1 &
    XCODE_PID=$!
    start_phase_monitor "$scheme" "$marker" "$build_log"
    start_watchdog
    set +e
    wait "$XCODE_PID"
    phase_exit=$?
    set -e
    stop_watchdog
    stop_phase_monitor
    XCODE_PID=""

    phase_ended=$(date +%s)
    crosscheck_log_failures "$build_log" "$phase_exit" || phase_exit=$?
    PHASE_EXITS[$label]="$phase_exit"
    PHASE_ELAPSED[$label]=$(( phase_ended - phase_started ))
    record_metric "$label:$ACTION" "finished" "$phase_ended"
    if [[ -f "$marker" ]]; then
        local host_ready_timestamp="$(< "$marker")"
        host_ready_timestamp="${host_ready_timestamp%%$'\t'*}"
        host_ready="$(python3 -c 'import sys; print(f"{float(sys.argv[2]) - float(sys.argv[1]):.2f}s")' "$phase_started" "$host_ready_timestamp")"
        record_metric "$label:test-host" "ready" "$host_ready_timestamp"
    fi
    PHASE_HOST_READY[$label]="$host_ready"
    HOST_MARKER=""

    if [[ "$phase_exit" -ne 0 ]]; then
        XCODE_EXIT="$phase_exit"
    fi
}

terminate_test_session() {
    if [[ -n "$HOST_MARKER" && -f "$HOST_MARKER" ]]; then
        local host_pid="$(cut -f2 "$HOST_MARKER" 2>/dev/null || true)"
        if [[ "$host_pid" == <-> ]] && kill -0 "$host_pid" 2>/dev/null; then
            kill -TERM "$host_pid" 2>/dev/null || true
        fi
    fi
    if [[ -n "$XCODE_PID" ]] && kill -0 "$XCODE_PID" 2>/dev/null; then
        kill -TERM -- "-$XCODE_PID" 2>/dev/null || kill -TERM "$XCODE_PID" 2>/dev/null || true
    fi
}

start_watchdog() {
    local timeout_seconds="${SLASHVIBE_TEST_PHASE_TIMEOUT_SECONDS:-600}"
    [[ "$timeout_seconds" == <-> ]] || {
        print -u2 -r -- "SLASHVIBE_TEST_PHASE_TIMEOUT_SECONDS must be a non-negative integer"
        exit 2
    }
    (( timeout_seconds > 0 )) || return 0

    # FDs are redirected to /dev/null: the watchdog body only writes files in RESULT_DIR and does not use stdout/stderr.
    # The key is cutting off inheritance of the script's stdout — otherwise when the script is consumed by a pipe (such as `| tail`),
    # after stop_watchdog kills the subshell, the orphaned `sleep` still holds the pipe's write end, and the consumer gets no
    # EOF until sleep times out (showing as the pipe still hanging tens of seconds, even the whole timeout window, after the script exits).
    (
        sleep "$timeout_seconds"
        if kill -0 "$XCODE_PID" 2>/dev/null; then
            capture_runtime_diagnostics "phase timeout after ${timeout_seconds}s"
            terminate_test_session
        fi
    ) </dev/null >/dev/null 2>&1 &
    WATCHDOG_PID=$!
}

on_interrupt() {
    capture_runtime_diagnostics "interrupted"
    if [[ -n "$XCODE_PID" ]] && kill -0 "$XCODE_PID" 2>/dev/null; then
        terminate_test_session
        wait "$XCODE_PID" 2>/dev/null || true
    fi
    exit 130
}

# Fallback verdict when the result bundle loses failure events. On Xcode 27.2 every failing Swift Testing expectation was seen to be
# dropped from the bundle (xctest logs "Failed to handle event" right before the ✘ line): xcodebuild reports success and the bundle
# holds no failure record, while the raw log has the ✘ lines. The raw log is the only record → treat it as a test failure and
# return 65; otherwise return 0, keeping xcodebuild's original verdict. Usage:
#   crosscheck_log_failures <test log> <xcodebuild exit code> || phase_exit=$?
crosscheck_log_failures() {
    local log_file="$1"
    local xcodebuild_exit="$2"
    [[ "$xcodebuild_exit" -eq 0 && -f "$log_file" ]] || return 0
    local failure_lines
    failure_lines=$(grep -c '^✘' "$log_file" 2>/dev/null || true)
    if [[ -n "$failure_lines" && "$failure_lines" -gt 0 ]]; then
        print -u2 -r -- "error: $failure_lines failure line(s) in the raw test log but xcodebuild reported success (result bundle lost failure events); treating as TEST FAILED"
        return 65
    fi
    return 0
}

cleanup() {
    local exit_status=$?
    stop_watchdog
    stop_phase_monitor
    if [[ "$exit_status" -ne 0 || "$KEEP_ARTIFACTS" == "1" ]]; then
        local artifact_root="$ROOT_DIR/.build/test-runs"
        local artifact_dir="$artifact_root/$(date +%Y%m%d-%H%M%S)-${TEST_RUN_LABEL}-exit${exit_status}-$$"
        mkdir -p "$artifact_root"
        mv "$RESULT_DIR" "$artifact_dir"
        RESULT_DIR=""
        print -r -- "diagnostics retained: $artifact_dir"
    elif [[ -n "$RESULT_DIR" ]]; then
        rm -rf "$RESULT_DIR"
    fi
    return "$exit_status"
}

trap on_interrupt INT TERM HUP
trap cleanup EXIT
